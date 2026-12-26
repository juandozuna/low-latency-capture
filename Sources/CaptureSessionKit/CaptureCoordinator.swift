import CaptureContracts
import Foundation

/// Connects devices, video, audio and the interface. Engine work runs strictly one step at a time.
@MainActor public final class CaptureCoordinator: StudioActions {
    private let state: StudioState
    private let catalog: any DeviceCatalog
    private let factories: [DeviceKind: any CaptureSourceFactory]
    private let presenter: any VideoPresenter
    private let audio: any AudioEngine
    private let store: ProfileStore
    private let system: any SystemServices
    private let probe: (any FrameSink)?
    private let tee: FrameTee

    private var source: (any CaptureSource)?
    /// Kept while a card is unplugged so it can be found again.
    private var wanted: DeviceDescriptor?
    private var loadedKey: String?
    private var work: Task<Void, Never>?
    private var generation = 0
    private var eventTask: Task<Void, Never>?
    private var audioUpdate: Task<Void, Never>?
    private var latencyTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var background: [Task<Void, Never>] = []
    private var isAudioRunning = false

    public init(state: StudioState, catalog: any DeviceCatalog, factories: [any CaptureSourceFactory],
                presenter: any VideoPresenter, audio: any AudioEngine, store: ProfileStore,
                system: any SystemServices, latencyProbe: (any FrameSink)?) {
        self.state = state
        self.catalog = catalog
        self.factories = Dictionary(factories.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        self.presenter = presenter
        self.audio = audio
        self.store = store
        self.system = system
        self.probe = latencyProbe
        tee = FrameTee(main: presenter.sink)
        state.actions = self
    }

    public func launch() {
        do { try store.load() } catch {
            state.notice = error as? ProfileStoreError == .damaged
                ? "The saved settings were damaged, so defaults are in use. The old file was kept next to the new one."
                : "The saved settings could not be read, so defaults are in use. Changes are not saved until the app is reopened, to protect the old file."
        }
        state.microphonePermission = system.permission(.microphone)
        state.isScanning = true
        background = [
            Task { [weak self, catalog] in
                for await devices in catalog.devices() { self?.devicesChanged(devices) }
            },
            Task { [weak self, audio] in
                for await devices in audio.devices() { self?.state.audioDevices = devices }
            },
            Task { [weak self, audio] in
                for await error in audio.errors() { self?.state.audioError = Self.message(forAudio: error) }
            },
            Task { [weak self] in
                var tick = 0
                while !Task.isCancelled {
                    self?.poll(tick)
                    tick += 1
                    try? await Task.sleep(for: .milliseconds(100)) // only throws on cancellation
                }
            },
        ]
    }

    /// Call before quitting so device buffer sizes are restored.
    public func shutDown() async {
        background.forEach { $0.cancel() }
        latencyTask?.cancel()
        saveNow()
        generation += 1
        await work?.value
        await stopEngines()
    }

    /// Lets a caller wait until queued engine work has finished.
    public func settle() async {
        while let current = work { await current.value; if current == work { break } }
        await audioUpdate?.value
    }

    // MARK: Devices

    private func devicesChanged(_ devices: [DeviceDescriptor]) {
        state.devices = devices
        state.isScanning = false
        if let wanted {
            if let same = devices.first(where: { $0.id == wanted.id }) ?? replacement(for: wanted, in: devices) {
                if case .unplugged = state.phase { connect(same) } else {
                    self.wanted = same
                    // macOS can list a card's sound a moment after its picture.
                    if same.audioDeviceUID != wanted.audioDeviceUID, !isAudioRunning { setAudio(state.audio) }
                }
            } else {
                unplugged(wanted)
            }
        } else if let first = devices.first(where: { $0.settingsKey == store.lastDevice }) ?? devices.first {
            connect(first)
        } else {
            state.phase = .noDevice
        }
    }

    /// The same model on another port, but only when there is exactly one, so it can't pick the wrong card.
    private func replacement(for old: DeviceDescriptor, in devices: [DeviceDescriptor]) -> DeviceDescriptor? {
        let matches = devices.filter { $0.settingsKey == old.settingsKey }
        return matches.count == 1 ? matches[0] : nil
    }

    private func unplugged(_ device: DeviceDescriptor) {
        if case .unplugged = state.phase { return }
        state.phase = .unplugged(deviceName: device.name)
        presenter.setFrozen(true)
        generation += 1 // abandons a start that is still in progress
        enqueue { await $0.stopEngines() }
    }

    private func connect(_ device: DeviceDescriptor) {
        saveNow()
        wanted = device
        state.selectedDeviceID = device.id
        loadRecord(for: device)
        presenter.apply(state.video)
        restart()
    }

    private func loadRecord(for device: DeviceDescriptor) {
        guard loadedKey != device.settingsKey else { return }
        loadedKey = device.settingsKey
        let record = store.record(for: device.settingsKey)
        state.video = record.video
        state.audio = record.audio
        state.profiles = record.profiles
        state.activeProfileID = record.activeProfileID
    }

    // MARK: Engines

    private func enqueue(_ step: @escaping @MainActor (CaptureCoordinator) async -> Void) {
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await step(self)
        }
    }

    private func restart() {
        generation += 1
        let run = generation
        state.phase = .connecting
        enqueue { me in
            // A newer request makes this one pointless.
            guard me.generation == run else { return }
            await me.stopEngines()
            await me.startEngines(run)
        }
    }

    private func stopEngines() async {
        eventTask?.cancel()
        eventTask = nil
        await source?.stop()
        source = nil
        await audio.stop()
        isAudioRunning = false
    }

    private func startEngines(_ run: Int) async {
        guard let device = wanted else { state.phase = .noDevice; return }
        if device.kind == .usb {
            let permission = system.permission(.camera)
            guard permission == .granted else { state.phase = .cameraPermission(permission); return }
        }
        guard let format = Self.format(state.video.format, for: device) else {
            state.phase = .failed(message: "\(device.name) did not report any video format. Unplug it and plug it back in.")
            return
        }
        if let remembered = state.video.format, remembered != format, device.kind == .usb {
            state.notice = "\(device.name) does not offer \(remembered.shortName) any more, so \(format.shortName) is in use."
        }
        state.video.format = format
        guard let factory = factories[device.kind] else {
            state.phase = .failed(message: "This kind of device is not supported.")
            return
        }
        do {
            let source = try factory.makeSource(for: device)
            if device.kind == .ndi { await startExternalAudio() }
            let audioSink = device.kind == .ndi ? audio.externalSink : nil
            guard generation == run else { await audio.stop(); return }
            self.source = source
            listen(to: source, run)
            presenter.setFrozen(false)
            try await source.start(format: format, video: tee, audio: audioSink)
            guard generation == run else { return }
            if device.kind == .usb { await startCardAudio(device) }
        } catch {
            guard generation == run else { return }
            await stopEngines()
            if generation == run { state.phase = Self.phase(for: error) }
        }
    }

    /// The remembered format when the card still offers it, otherwise the best one.
    static func format(_ remembered: VideoFormat?, for device: DeviceDescriptor) -> VideoFormat? {
        if let remembered, let same = device.formats.first(where: {
            $0.width == remembered.width && $0.height == remembered.height && $0.pixelFormat == remembered.pixelFormat
                && abs($0.frameRate - remembered.frameRate) < 0.02
        }) { return same }
        // NDI senders decide the format and announce it only once connected, through `.started`.
        if device.kind == .ndi, device.formats.isEmpty {
            return VideoFormat(width: 1920, height: 1080, frameRate: 60, pixelFormat: 0, codec: .ndi)
        }
        return device.formats.first
    }

    static func phase(for error: any Error) -> StagePhase {
        switch error as? CaptureError {
        case .permissionDenied: .cameraPermission(.denied)
        case .deviceNotFound: .failed(message: "The device is no longer there. Plug it back in, then choose Retry.")
        case .deviceBusy: .failed(message: "Another app is using this device. Close it there, then choose Retry.")
        case .formatNotSupported: .failed(message: "The device refused this format. Choose another resolution or frame rate.")
        case .runtimeMissing(let name): .failed(message: "\(name) is not installed, so this source can't be opened.")
        case .system(let detail): .failed(message: "The device could not be opened. \(detail)")
        case nil: .failed(message: "The device could not be opened. macOS said: \(error.localizedDescription)")
        }
    }

    private func listen(to source: any CaptureSource, _ run: Int) {
        let events = source.events
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self, self.generation == run else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: CaptureEvent) {
        switch event {
        case .started(let format):
            state.video.format = listed(format)
            state.phase = .playing
        case .pictureRestored: state.phase = .playing
        case .noPicture: state.phase = .noPicture
        case .disconnected: if let wanted { unplugged(wanted) }
        case .formatChangedByOtherApp(let format): state.phase = .inUseElsewhere(current: format)
        case .failed(let error):
            state.phase = Self.phase(for: error)
            generation += 1
            enqueue { await $0.stopEngines() }
        }
    }

    /// Cards report rates like 60.0002, which must still match the entry in the format list.
    private func listed(_ actual: VideoFormat) -> VideoFormat {
        wanted?.formats.first {
            $0.width == actual.width && $0.height == actual.height && $0.pixelFormat == actual.pixelFormat
                && abs($0.frameRate - actual.frameRate) < 0.02
        } ?? actual
    }

    // MARK: Audio

    private func startCardAudio(_ device: DeviceDescriptor) async {
        state.microphonePermission = system.permission(.microphone)
        guard state.microphonePermission == .granted else { return }
        guard state.audio.inputUID != nil || device.audioDeviceUID != nil else {
            state.audioError = "No audio input was found for this card. Choose one in the Audio tab."
            return
        }
        await reportingAudioErrors { try await $0.audio.start(settings: $0.state.audio, fallbackInputUID: device.audioDeviceUID) }
    }

    private func startExternalAudio() async {
        await reportingAudioErrors { _ = try await $0.audio.startExternal(settings: $0.state.audio) }
    }

    /// Sound problems never stop the picture.
    private func reportingAudioErrors(_ step: (CaptureCoordinator) async throws -> Void) async {
        do {
            try await step(self)
            isAudioRunning = true
            state.audioError = nil
        } catch {
            isAudioRunning = false
            state.audioError = Self.message(forAudio: error)
        }
    }

    static func message(forAudio error: any Error) -> String {
        switch error as? AudioEngineError {
        case .permissionDenied: "macOS is blocking the card's sound. Allow the microphone for this app in System Settings."
        case .deviceNotFound: "The chosen audio device is not connected. Choose another one in the Audio tab."
        case .formatNotSupported: "The audio device uses a format this app can't play."
        case .system(let operation, let status): "Sound stopped: the app could not \(operation) (error \(status)). Choose another audio device, or unplug the card and plug it back in."
        case nil: "Sound could not start. macOS said: \(error.localizedDescription)"
        }
    }

    // MARK: Status

    private func poll(_ tick: Int) {
        let audioStatus = audio.status()
        // Sound came back by itself, for example after a device was plugged in again.
        if audioStatus.isRunning, !state.audioStatus.isRunning {
            state.audioError = nil
            isAudioRunning = true
        }
        if audioStatus != state.audioStatus { state.audioStatus = audioStatus }
        guard tick % 5 == 0 else { return }
        let videoStatus = presenter.status()
        if let problem = videoStatus.problem, state.phase == .playing {
            state.phase = .failed(message: "The picture could not be drawn. \(problem)")
            generation += 1
            enqueue { await $0.stopEngines() }
        }
        state.stats.append(StatsSample(time: Date(), video: videoStatus, audio: audioStatus))
        if state.stats.count > 120 { state.stats.removeFirst(state.stats.count - 120) }
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        guard let key = loadedKey else { return }
        var record = DeviceRecord()
        record.video = state.video
        record.audio = state.audio
        record.profiles = state.profiles
        record.activeProfileID = state.activeProfileID
        do { try store.save(record, for: key) } catch {
            state.notice = "Settings could not be saved. macOS said: \(error.localizedDescription)"
        }
    }

    // MARK: StudioActions

    public func rescan() {
        state.isScanning = true
        Task { [weak self, catalog] in
            await catalog.rescan()
            self?.state.isScanning = false
        }
    }

    public func select(_ id: DeviceID) {
        guard let device = state.devices.first(where: { $0.id == id }) else { return }
        if id == wanted?.id, state.phase == .playing { return }
        if id != wanted?.id { presenter.clear() }
        connect(device)
    }

    public func setVideo(_ settings: VideoSettings) {
        let formatChanged = settings.format != state.video.format
        state.video = settings
        presenter.apply(settings)
        scheduleSave()
        if formatChanged { restart() }
    }

    public func setAudio(_ settings: AudioSettings) {
        state.audio = settings
        scheduleSave()
        audioUpdate?.cancel()
        audioUpdate = Task { [weak self] in
            // Sliders send many values. Wait for engine work and apply only the newest.
            await self?.work?.value
            guard let self, !Task.isCancelled, let device = self.wanted, self.source != nil else { return }
            if self.isAudioRunning {
                await self.reportingAudioErrors { try await $0.audio.update(settings: $0.state.audio) }
            } else if device.kind == .usb {
                await self.startCardAudio(device)
            } else {
                await self.startExternalAudio()
            }
        }
    }

    public func requestCameraPermission() {
        Task {
            let result = await system.requestPermission(.camera)
            if result == .granted { restart() } else { state.phase = .cameraPermission(result) }
        }
    }

    public func requestMicrophonePermission() {
        Task {
            state.microphonePermission = await system.requestPermission(.microphone)
            if state.microphonePermission == .granted { setAudio(state.audio) }
        }
    }

    public func openSystemSettings(for permission: SystemPermission) { system.openSettings(for: permission) }
    public func reclaimFormat() { restart() }
    public func retry() { restart() }
    public func toggleFullScreen() { system.toggleFullScreen() }

    public func saveProfile(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let profile = DeviceProfile(name: trimmed, video: state.video, audio: state.audio)
        state.profiles.append(profile)
        state.activeProfileID = profile.id
        saveNow()
    }

    public func selectProfile(_ id: UUID) {
        guard let profile = state.profiles.first(where: { $0.id == id }) else { return }
        state.activeProfileID = id
        setVideo(profile.video)
        setAudio(profile.audio)
    }

    public func deleteProfile(_ id: UUID) {
        state.profiles.removeAll { $0.id == id }
        if state.activeProfileID == id { state.activeProfileID = nil }
        saveNow()
    }

    public func resetToDefaults() {
        state.activeProfileID = nil
        var video = VideoSettings()
        video.format = wanted?.formats.first
        setVideo(video)
        setAudio(AudioSettings())
    }

    public func runLatencyTest(on displayID: UInt32) {
        guard latencyTask == nil else { return }
        guard state.phase == .playing else {
            state.latencyTest = .failed("Start playing from the card before running the test.")
            return
        }
        state.latencyTest = .running
        tee.setProbe(probe)
        latencyTask = Task {
            defer { tee.setProbe(nil); latencyTask = nil }
            do { state.latencyTest = .done(try await system.runLatencyTest(on: displayID, samples: 30)) } catch {
                switch error {
                case LatencyTestError.flashNotSeen:
                    state.latencyTest = .failed("The flash never came back. Check that this display's HDMI signal goes into the card.")
                case LatencyTestError.displayNotFound:
                    state.latencyTest = .failed("The chosen display is no longer connected. Choose another one and run the test again.")
                case LatencyTestError.cancelled, is CancellationError: state.latencyTest = .idle
                default: state.latencyTest = .failed("The test stopped. macOS said: \(error.localizedDescription)")
                }
            }
        }
    }

    public func cancelLatencyTest() { latencyTask?.cancel() }

    public func openEncoderPage() {
        guard let device = state.selectedDevice else { return }
        system.openEncoderPage(for: device)
    }
}
