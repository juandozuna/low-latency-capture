import CaptureContracts
import CoreAudio

/// Whether the input's own volume leaves samples untouched, which Dolby detection needs.
public enum InputGainState: Sendable, Equatable {
    case unity
    case adjusted
    case muted
    case unknown
}

struct HALDevice {
    let id: AudioObjectID

    static func all() throws -> [HALDevice] {
        try HAL.objects(HAL.system, HAL.address(kAudioHardwarePropertyDevices), "list audio devices").map(HALDevice.init)
    }

    static func find(uid: String) throws -> HALDevice {
        guard let device = try all().first(where: { (try? $0.uid()) == uid }) else {
            throw AudioEngineError.deviceNotFound(uid)
        }
        return device
    }

    static func defaultOutput() throws -> HALDevice {
        let id = try HAL.get(HAL.system, HAL.address(kAudioHardwarePropertyDefaultOutputDevice),
                             AudioObjectID(kAudioObjectUnknown), "read default output")
        guard id != kAudioObjectUnknown else { throw AudioEngineError.deviceNotFound("default output") }
        return HALDevice(id: id)
    }

    func uid() throws -> String {
        try HAL.string(id, HAL.address(kAudioDevicePropertyDeviceUID), "read device UID")
    }

    func name() throws -> String {
        try HAL.string(id, HAL.address(kAudioObjectPropertyName), "read device name")
    }

    /// Summed over all streams of the scope.
    func channels(_ scope: AudioObjectPropertyScope) throws -> Int {
        try HAL.data(id, HAL.address(kAudioDevicePropertyStreamConfiguration, scope), "read channel count") { raw, size in
            guard size > 0 else { return 0 }
            let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            return list.reduce(0) { $0 + Int($1.mNumberChannels) }
        }
    }

    func sampleRate() throws -> Double {
        try HAL.get(id, HAL.address(kAudioDevicePropertyNominalSampleRate), 0.0, "read sample rate")
    }

    func bufferFrameRange() throws -> ClosedRange<Int> {
        let range = try HAL.get(id, HAL.address(kAudioDevicePropertyBufferFrameSizeRange), AudioValueRange(),
                                "read buffer range")
        let low = Int(range.mMinimum)
        return low...max(low, Int(range.mMaximum))
    }

    func bufferFrames() throws -> Int {
        Int(try HAL.get(id, HAL.address(kAudioDevicePropertyBufferFrameSize), UInt32(0), "read buffer size"))
    }

    func setBufferFrames(_ frames: Int) throws {
        try HAL.set(id, HAL.address(kAudioDevicePropertyBufferFrameSize), UInt32(frames), "set buffer size")
    }

    func description() throws -> AudioDevice {
        AudioDevice(uid: try uid(), name: try name(),
                    inputChannels: try channels(kAudioObjectPropertyScopeInput),
                    outputChannels: try channels(kAudioObjectPropertyScopeOutput),
                    sampleRate: try sampleRate(), bufferFrameRange: try bufferFrameRange())
    }

    /// IOProcs are read and written as 32-bit float; anything else is refused.
    func requireFloatStreams(_ scope: AudioObjectPropertyScope) throws {
        for stream in try streams(scope) {
            let format = try HAL.get(stream, HAL.address(kAudioStreamPropertyVirtualFormat),
                                     AudioStreamBasicDescription(), "read stream format")
            guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBitsPerChannel == 32 else { throw AudioEngineError.formatNotSupported }
        }
    }

    func latency(_ scope: AudioObjectPropertyScope, buffer: Int) throws -> DeviceLatency {
        func frames(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope) throws -> Int {
            let address = HAL.address(selector, scope)
            guard HAL.has(object, address) else { return 0 }
            return Int(try HAL.get(object, address, UInt32(0), "read device latency"))
        }
        let stream = try streams(scope).first
        return DeviceLatency(
            device: try frames(id, kAudioDevicePropertyLatency, scope),
            safetyOffset: try frames(id, kAudioDevicePropertySafetyOffset, scope),
            stream: try stream.map { try frames($0, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal) } ?? 0,
            buffer: buffer)
    }

    /// Channel labels of the output's preferred layout, empty when the device has none.
    func preferredLabels() throws -> [UInt32] {
        let address = HAL.address(kAudioDevicePropertyPreferredChannelLayout, kAudioObjectPropertyScopeOutput)
        guard HAL.has(id, address) else { return [] }
        return try HAL.data(id, address, "read channel layout") { raw, size in
            try ChannelLayout.labels(raw, size: size)
        }
    }

    /// Zero-based preferred stereo pair.
    func preferredStereoPair() throws -> (Int, Int) {
        let address = HAL.address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput)
        guard HAL.has(id, address) else { return (0, 1) }
        let pair = try HAL.get(id, address, (UInt32(1), UInt32(2)), "read stereo channels")
        return (max(0, Int(pair.0) - 1), max(0, Int(pair.1) - 1))
    }

    /// Keeps an output IOProc from also opening the device's microphone.
    func disableInputStreams(for proc: AudioDeviceIOProcID) throws {
        let count = try streams(kAudioObjectPropertyScopeInput).count
        guard count > 0 else { return }
        let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \AudioHardwareIOProcStreamUsage.mStreamIsOn)!
        let size = flags + count * MemoryLayout<UInt32>.stride
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        raw.storeBytes(of: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        let countOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \AudioHardwareIOProcStreamUsage.mNumberStreams)!
        raw.storeBytes(of: UInt32(count), toByteOffset: countOffset, as: UInt32.self)
        var address = HAL.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        try HAL.check(AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(size), raw), "disable unused input")
    }

    /// Reads the controls, never writes them.
    func inputGain() -> (state: InputGainState, addresses: [AudioObjectPropertyAddress]) {
        var state = InputGainState.unity
        var addresses: [AudioObjectPropertyAddress] = []
        do {
            let count = try channels(kAudioObjectPropertyScopeInput)
            var muted = false
            for element in 0...UInt32(count) {
                let mute = HAL.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput, element)
                if HAL.has(id, mute) {
                    addresses.append(mute)
                    if try HAL.get(id, mute, UInt32(0), "read input mute") != 0 { muted = true }
                }
                // Unity means 0 dB: a full-scale slider may still add gain.
                let decibels = HAL.address(kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyScopeInput, element)
                let scalar = HAL.address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, element)
                if HAL.has(id, decibels) {
                    addresses.append(decibels)
                    if abs(try HAL.get(id, decibels, Float(0), "read input volume")) > 0.05 { state = .adjusted }
                } else if HAL.has(id, scalar) {
                    addresses.append(scalar)
                    if try HAL.get(id, scalar, Float(1), "read input volume") < 0.999 { state = .adjusted }
                }
            }
            if muted { state = .muted }
        } catch {
            state = .unknown
        }
        return (state, addresses)
    }

    private func streams(_ scope: AudioObjectPropertyScope) throws -> [AudioObjectID] {
        try HAL.objects(id, HAL.address(kAudioDevicePropertyStreams, scope), "list streams")
    }
}
