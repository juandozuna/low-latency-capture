import AVFoundation
import CaptureContracts
import CoreAudio
import Foundation

/// `AudioEngine` directly on the Core Audio HAL.
public final class CoreAudioEngine: AudioEngine, @unchecked Sendable {
    private struct Wanted {
        /// Nil means audio comes from the external sink.
        var inputUID: String?
        var fallbackInputUID: String?
        var external: Bool
        var settings: AudioSettings
    }

    private let queue = DispatchQueue(label: "audio.engine", qos: .userInitiated)
    private let sink = ExternalSink()

    // Queue only.
    private var wanted: Wanted?
    private var restartPending = false
    private var hardwareListeners: [HALListener] = []
    private var deviceListeners: [HALListener] = []

    // Guarded by `lock`, so that polling never waits on device work.
    private let lock = NSLock()
    private var session: AudioSession?
    private var failure: AudioEngineError?
    private var deviceSubscribers: [UUID: AsyncStream<[AudioDevice]>.Continuation] = [:]
    private var errorSubscribers: [UUID: AsyncStream<AudioEngineError>.Continuation] = [:]

    public init() {}

    deinit {
        session?.close()
    }

    // MARK: - AudioEngine

    public func devices() -> AsyncStream<[AudioDevice]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                locked { self.deviceSubscribers[id] = nil }
            }
            queue.async { [weak self] in
                guard let self else { return continuation.finish() }
                locked { self.deviceSubscribers[id] = continuation }
                watchHardware()
                continuation.yield(currentDevices())
            }
        }
    }

    public func start(settings: AudioSettings, fallbackInputUID: String?) async throws {
        try await perform { engine in
            try engine.begin(Wanted(inputUID: settings.inputUID, fallbackInputUID: fallbackInputUID,
                                    external: false, settings: settings))
        }
    }

    public var externalSink: any AudioSink { sink }

    public func startExternal(settings: AudioSettings) async throws -> any AudioSink {
        try await perform { engine in
            try engine.begin(Wanted(inputUID: nil, fallbackInputUID: nil, external: true, settings: settings))
        }
        return sink
    }

    public func update(settings: AudioSettings) async throws {
        try await perform { engine in
            guard var wanted = engine.wanted else { return }
            let old = wanted.settings
            wanted.settings = settings
            wanted.inputUID = settings.inputUID
            engine.wanted = wanted
            let needsRestart = old.outputUID != settings.outputUID || old.bufferFrames != settings.bufferFrames
                || (!wanted.external && old.inputUID != settings.inputUID)
            if needsRestart {
                try engine.begin(wanted)
            } else {
                engine.locked { engine.session }?.apply(settings)
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.wanted = nil
                self.closeSession()
                self.locked { self.failure = nil }
                continuation.resume()
            }
        }
    }

    public func status() -> AudioStatus {
        locked { session }?.status() ?? AudioStatus()
    }

    // MARK: - Beyond the protocol

    /// Problems that happen while running, such as an unplugged device or a failed recovery.
    public func errors() -> AsyncStream<AudioEngineError> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                locked { self.errorSubscribers[id] = nil }
            }
            locked { self.errorSubscribers[id] = continuation }
        }
    }

    /// Why the engine is silent, nil after a successful start or recovery.
    public var lastError: AudioEngineError? { locked { failure } }

    /// Anything but `.unity` means Dolby detection cannot work and a bitstream would be heard as noise.
    /// The engine never changes the control itself.
    public var inputGain: InputGainState {
        locked { session }?.gain.access { $0 } ?? .unknown
    }

    // MARK: - Queue

    private func perform(_ work: @escaping @Sendable (CoreAudioEngine) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { continuation.resume(with: Result { try work(self) }) }
        }
    }

    private func begin(_ new: Wanted) throws {
        wanted = nil
        closeSession()
        watchHardware()
        do {
            try open(new)
        } catch {
            locked { failure = error as? AudioEngineError }
            // Kept, so a device that comes back restarts the sound. Permission needs the user first.
            if error as? AudioEngineError != .permissionDenied { wanted = new }
            throw error
        }
        wanted = new
    }

    private func open(_ wanted: Wanted) throws {
        var inputUID: String?
        if !wanted.external {
            // Checked, never requested: asking belongs to the interface.
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                throw AudioEngineError.permissionDenied
            }
            guard let uid = wanted.inputUID ?? wanted.fallbackInputUID else {
                throw AudioEngineError.deviceNotFound("audio input")
            }
            inputUID = uid
        }
        let callbacks = AudioSession.Callbacks(
            queue: queue,
            changed: { [weak self] in self?.scheduleRestart() },
            failed: { [weak self] in self?.report($0) })
        let opened = try AudioSession(inputUID: inputUID, settings: wanted.settings, callbacks: callbacks)
        locked {
            session = opened
            failure = nil
        }
        sink.attach(wanted.external ? opened.stage : nil)
    }

    private func closeSession() {
        sink.attach(nil)
        let old = locked {
            defer { session = nil }
            return session
        }
        old?.close()
    }

    /// Runs on `queue`. Device changes arrive in bursts, so wait for them to settle.
    private func scheduleRestart() {
        guard wanted != nil, !restartPending else { return }
        restartPending = true
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            restartPending = false
            guard let wanted else { return }
            closeSession()
            do {
                try open(wanted)
            } catch {
                report(error as? AudioEngineError ?? .system(operation: "restart audio", status: -1))
            }
        }
    }

    private func report(_ error: AudioEngineError) {
        let subscribers = locked {
            failure = error
            return Array(errorSubscribers.values)
        }
        for subscriber in subscribers { subscriber.yield(error) }
    }

    private func watchHardware() {
        guard hardwareListeners.isEmpty else { return }
        do {
            hardwareListeners = [try HALListener(
                HAL.system, HAL.address(kAudioHardwarePropertyDevices), queue: queue) { [weak self] in
                    self?.devicesChanged()
                }]
        } catch {
            report(error as? AudioEngineError ?? .system(operation: "watch audio devices", status: -1))
        }
        watchDevices()
    }

    private func devicesChanged() {
        watchDevices()
        publishDevices()
        // A wanted device may be back.
        if locked({ session }) == nil { scheduleRestart() }
    }

    private func watchDevices() {
        deviceListeners = []
        do {
            for device in try HALDevice.all() {
                for address in [HAL.address(kAudioDevicePropertyNominalSampleRate),
                                HAL.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
                                HAL.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)] {
                    deviceListeners.append(try HALListener(device.id, address, queue: queue) { [weak self] in
                        self?.publishDevices()
                    })
                }
            }
        } catch {
            report(error as? AudioEngineError ?? .system(operation: "watch audio devices", status: -1))
        }
    }

    private func publishDevices() {
        let subscribers = locked { Array(deviceSubscribers.values) }
        guard !subscribers.isEmpty else { return }
        let list = currentDevices()
        for subscriber in subscribers { subscriber.yield(list) }
    }

    private func currentDevices() -> [AudioDevice] {
        do {
            // A device can vanish between being listed and being read; it is left out.
            return try HALDevice.all().compactMap { try? $0.description() }
        } catch {
            report(error as? AudioEngineError ?? .system(operation: "list audio devices", status: -1))
            return []
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Where NDI audio goes. Stays valid across restarts; audio is dropped while the engine is stopped.
final class ExternalSink: AudioSink, @unchecked Sendable {
    private let lock = NSLock()
    private var stage: InputStage?

    func attach(_ new: InputStage?) {
        lock.lock()
        stage = new
        lock.unlock()
    }

    func receive(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double) {
        lock.lock()
        defer { lock.unlock() }
        stage?.receive(samples: samples, frames: frames, channels: channels, sampleRate: sampleRate)
    }
}
