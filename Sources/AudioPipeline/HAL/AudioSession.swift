import CaptureContracts
import CoreAudio
import Foundation
import LLCCore

private let inputProc: AudioDeviceIOProc = { _, _, input, _, _, _, client in
    let stage = Unmanaged<InputStage>.fromOpaque(client!).takeUnretainedValue()
    stage.process(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
    return noErr
}

private let outputProc: AudioDeviceIOProc = { _, _, _, _, output, _, client in
    Unmanaged<Renderer>.fromOpaque(client!).takeUnretainedValue().render(UnsafeMutableAudioBufferListPointer(output))
    return noErr
}

/// One run of the engine against fixed devices. Used only from the engine's queue, except `status()`.
final class AudioSession: @unchecked Sendable {
    struct Callbacks {
        var queue: DispatchQueue
        /// A device or route changed and the session has to be rebuilt.
        var changed: @Sendable () -> Void
        var failed: @Sendable (AudioEngineError) -> Void
    }

    private struct Proc {
        var device: AudioObjectID
        var id: AudioDeviceIOProcID
    }

    let core: AudioCore
    let stage: InputStage
    private let renderer: Renderer
    private let callbacks: Callbacks
    private var decodeThread: DecodeThread?
    private var procs: [Proc] = []
    private var restores: [(device: HALDevice, frames: Int)] = []
    private var listeners: [HALListener] = []

    private var inputLatency = DeviceLatency()
    private let inputRate: Double
    private var outputLatency = DeviceLatency()
    private let outputRate: Double
    private let outputChannels: Int
    private let labels: [UInt32]
    private let stereoPair: (Int, Int)
    private var bufferFrames = 0
    let gain = Shared(InputGainState.unknown)

    /// `inputUID` nil means audio is pushed in from outside (NDI).
    init(inputUID: String?, settings: AudioSettings, callbacks: Callbacks) throws {
        self.callbacks = callbacks
        let input = try inputUID.map { try HALDevice.find(uid: $0) }
        let output = try settings.outputUID.map { try HALDevice.find(uid: $0) } ?? HALDevice.defaultOutput()

        outputChannels = try output.channels(kAudioObjectPropertyScopeOutput)
        outputRate = try output.sampleRate()
        guard outputChannels > 0, outputRate > 0 else { throw AudioEngineError.formatNotSupported }
        try output.requireFloatStreams(kAudioObjectPropertyScopeOutput)
        labels = try output.preferredLabels()
        stereoPair = try output.preferredStereoPair()

        if let input {
            guard try input.channels(kAudioObjectPropertyScopeInput) > 0 else { throw AudioEngineError.formatNotSupported }
            try input.requireFloatStreams(kAudioObjectPropertyScopeInput)
            inputRate = try input.sampleRate()
        } else {
            inputRate = 0
        }

        core = try AudioCore()
        guard let stage = InputStage(core: core, sampleRate: inputRate) else {
            throw AudioEngineError.system(operation: "create bitstream detector", status: KERN_RESOURCE_SHORTAGE)
        }
        self.stage = stage
        renderer = Renderer(core: core, outputRate: outputRate)

        // Buffer sizes may be changed from here on; every exit has to restore them.
        do {
            var frames: [AudioObjectID: Int] = [:]
            for device in [input, output].compactMap({ $0 }) where frames[device.id] == nil {
                frames[device.id] = try setBuffer(of: device, to: settings.bufferFrames)
            }
            bufferFrames = frames.values.max() ?? 0
            inputLatency = try input.map {
                try $0.latency(kAudioObjectPropertyScopeInput, buffer: frames[$0.id] ?? 0)
            } ?? DeviceLatency()
            outputLatency = try output.latency(kAudioObjectPropertyScopeOutput, buffer: frames[output.id] ?? 0)
            apply(settings)
            try watch(input: input, output: output, followsDefault: settings.outputUID == nil)
            if let input {
                decodeThread = DecodeThread(core: core, onFailure: callbacks.failed)
                try start(input, inputProc, client: Unmanaged.passUnretained(stage).toOpaque())
            }
            try start(output, outputProc, client: Unmanaged.passUnretained(renderer).toOpaque(), outputOnly: true)
        } catch {
            close()
            throw error
        }
    }

    func apply(_ settings: AudioSettings) {
        core.apply(settings, outputChannels: outputChannels, labels: labels, stereoPair: stereoPair)
    }

    /// Fades out, stops both devices and puts their buffer sizes back.
    func close() {
        if !procs.isEmpty {
            core.parameters.access { $0.isMuted = true }
            Thread.sleep(forTimeInterval: 0.03)
        }
        listeners = []
        for proc in procs {
            // A device that was unplugged has already taken its IOProc with it.
            report(AudioDeviceStop(proc.device, proc.id), "stop audio device", device: proc.device)
            report(AudioDeviceDestroyIOProcID(proc.device, proc.id), "release audio callback", device: proc.device)
        }
        procs = []
        decodeThread?.stop()
        decodeThread = nil
        restores.forEach(putBack)
        restores = []
    }

    /// Separate from `close()`: inlined there, it crashes the Swift 6.4 optimiser.
    @inline(never) private func putBack(_ restore: (device: HALDevice, frames: Int)) {
        do { try restore.device.setBufferFrames(restore.frames) } catch {
            if isAlive(restore.device.id) { callbacks.failed(asAudioError(error)) }
        }
    }

    func status() -> AudioStatus {
        var producer = ProducerState(), decoder = DecoderState(), rendered = RenderState()
        core.producer.access { producer = $0 }
        core.decoder.access { decoder = $0 }
        core.rendered.access { rendered = $0 }

        var status = AudioStatus()
        status.isRunning = true
        status.format = Self.format(producer: producer, decoder: decoder)
        status.sampleRate = rendered.sampleRate > 0 ? rendered.sampleRate : producer.sampleRate
        status.peaks = (0..<rendered.channels).map { rendered.peaks[$0] }
        let sourceRate = rendered.sampleRate > 0 ? rendered.sampleRate : outputRate
        let filtering = rendered.source == .silent ? 0 : Double(Resampler.latencyFrames)
        status.latencyMilliseconds = Latency.milliseconds(
            input: inputLatency, inputRate: inputRate, ringFrames: rendered.ringFrames + filtering,
            sourceRate: sourceRate, output: outputLatency, outputRate: outputRate)
        status.clockDriftPPM = rendered.driftPPM
        status.underruns = rendered.underruns
        status.bufferFrames = bufferFrames
        status.inputGain = gain.access { $0 }
        return status
    }

    static func format(producer: ProducerState, decoder: DecoderState) -> DetectedAudioFormat {
        guard producer.hasSignal else { return .none }
        switch producer.bitstream {
        case LLC_BITSTREAM_AC3:
            return decoder.failed ? .unsupported("Dolby Digital (decode failed)") : .dolbyDigital(channels: decoder.channels)
        case LLC_BITSTREAM_EAC3:
            return decoder.failed ? .unsupported("Dolby Digital Plus (decode failed)")
                : .dolbyDigitalPlus(channels: decoder.channels)
        case LLC_BITSTREAM_DTS: return .unsupported("DTS")
        case LLC_BITSTREAM_TRUEHD: return .unsupported("Dolby TrueHD")
        case LLC_BITSTREAM_OTHER: return .unsupported("Unknown bitstream")
        default: return producer.source == .pcm ? .pcm(channels: producer.channels) : .none
        }
    }

    private func setBuffer(of device: HALDevice, to requested: Int) throws -> Int {
        let range = try device.bufferFrameRange()
        let previous = try device.bufferFrames()
        let wanted = min(max(requested, range.lowerBound), range.upperBound)
        guard wanted != previous else { return previous }
        do {
            try device.setBufferFrames(wanted)
            restores.append((device, previous))
        } catch {
            // The device keeps its own size; sound still works, with more delay. `status()` reports the size.
        }
        return try device.bufferFrames()
    }

    private func start(_ device: HALDevice, _ proc: AudioDeviceIOProc, client: UnsafeMutableRawPointer,
                       outputOnly: Bool = false) throws {
        var created: AudioDeviceIOProcID?
        try HAL.check(AudioDeviceCreateIOProcID(device.id, proc, client, &created), "create audio callback")
        guard let created else { throw AudioEngineError.system(operation: "create audio callback", status: -1) }
        procs.append(Proc(device: device.id, id: created))
        if outputOnly { try device.disableInputStreams(for: created) }
        try HAL.check(AudioDeviceStart(device.id, created), "start audio device")
    }

    private func watch(input: HALDevice?, output: HALDevice, followsDefault: Bool) throws {
        func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                    _ handler: @escaping @Sendable () -> Void) throws {
            listeners.append(try HALListener(object, address, queue: callbacks.queue, handler: handler))
        }
        let changed = callbacks.changed
        for (device, scope) in [(input, kAudioObjectPropertyScopeInput), (output, kAudioObjectPropertyScopeOutput)] {
            guard let device else { continue }
            try listen(device.id, HAL.address(kAudioDevicePropertyDeviceIsAlive), changed)
            try listen(device.id, HAL.address(kAudioDevicePropertyNominalSampleRate), changed)
            try listen(device.id, HAL.address(kAudioDevicePropertyStreamConfiguration, scope), changed)
        }
        if followsDefault {
            try listen(HAL.system, HAL.address(kAudioHardwarePropertyDefaultOutputDevice), changed)
        }
        if let input {
            let (state, addresses) = input.inputGain()
            gain.access { $0 = state }
            let gain = gain
            for address in addresses {
                try listen(input.id, address) { gain.access { $0 = input.inputGain().state } }
            }
        }
    }

    private func isAlive(_ device: AudioObjectID) -> Bool {
        let alive = try? HAL.get(device, HAL.address(kAudioDevicePropertyDeviceIsAlive), UInt32(0), "read device state")
        return alive == 1
    }

    private func report(_ status: OSStatus, _ operation: String, device: AudioObjectID) {
        if status != noErr && isAlive(device) { callbacks.failed(.system(operation: operation, status: status)) }
    }

    private func asAudioError(_ error: Error) -> AudioEngineError {
        error as? AudioEngineError ?? .system(operation: "audio", status: -1)
    }
}
