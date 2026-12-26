import Foundation
import Observation

public enum PermissionState: Sendable, Equatable { case unknown, notDetermined, granted, denied }

public enum StagePhase: Sendable, Equatable {
    case noDevice
    case cameraPermission(PermissionState)
    case connecting
    case playing
    case noPicture
    case unplugged(deviceName: String)
    case inUseElsewhere(current: VideoFormat)
    case failed(message: String)
}

public struct StatsSample: Sendable, Equatable, Identifiable {
    public var time: Date
    public var video: VideoStatus
    public var audio: AudioStatus
    public var id: Date { time }
    public init(time: Date, video: VideoStatus, audio: AudioStatus) { self.time = time; self.video = video; self.audio = audio }
}

public struct DisplayInfo: Sendable, Equatable, Identifiable {
    public var id: UInt32
    public var name: String
    public var refreshRate: Double
    public init(id: UInt32, name: String, refreshRate: Double) { self.id = id; self.name = name; self.refreshRate = refreshRate }
}

public enum LatencyTestState: Sendable, Equatable { case idle, running, done(LatencyResult), failed(String) }

/// Everything the interface shows. The app's coordinator writes it, views read it and call `actions`.
@MainActor @Observable public final class StudioState {
    public var devices: [DeviceDescriptor] = []
    public var selectedDeviceID: DeviceID?
    public var isScanning = false
    /// Why a kind of source is missing from the list, for example when the NDI library is not installed.
    public var sourcesNote: String?
    public var phase: StagePhase = .noDevice
    public var microphonePermission: PermissionState = .unknown
    /// Read only for views. Change through `actions` so the engines are updated too.
    public var video = VideoSettings()
    public var audio = AudioSettings()
    public var audioDevices: [AudioDevice] = []
    public var audioStatus = AudioStatus()
    public var audioError: String?
    public var profiles: [DeviceProfile] = []
    public var activeProfileID: UUID?
    public var displays: [DisplayInfo] = []
    /// Display the window is on.
    public var currentDisplayID: UInt32?
    public var isFullScreen = false
    public var isStatsOverlayVisible = false
    /// Oldest first, about 60 seconds.
    public var stats: [StatsSample] = []
    public var latencyTest: LatencyTestState = .idle
    /// One-off problem the user should know about, for example settings that could not be saved.
    public var notice: String?
    @ObservationIgnored public weak var actions: (any StudioActions)?
    public init() {}

    public var selectedDevice: DeviceDescriptor? { devices.first { $0.id == selectedDeviceID } }
    public var currentDisplay: DisplayInfo? { displays.first { $0.id == currentDisplayID } }
    /// True when Smooth mode cannot pace frames evenly, for example 60 fps on a 75 Hz display.
    public var willJudder: Bool {
        guard video.displayMode == .smooth, let fps = video.format?.frameRate, let hz = currentDisplay?.refreshRate, fps > 0, hz > 0 else { return false }
        let ratio = hz / fps
        return abs(ratio - ratio.rounded()) > 0.02 || ratio < 0.98
    }
}

@MainActor public protocol StudioActions: AnyObject {
    func rescan()
    func select(_ id: DeviceID)
    func setVideo(_ settings: VideoSettings)
    func setAudio(_ settings: AudioSettings)
    func requestCameraPermission()
    func requestMicrophonePermission()
    func openSystemSettings(for permission: SystemPermission)
    /// Takes back the format after another app changed it.
    func reclaimFormat()
    func retry()
    func toggleFullScreen()
    func saveProfile(named: String)
    func selectProfile(_ id: UUID)
    func deleteProfile(_ id: UUID)
    func resetToDefaults()
    func runLatencyTest(on displayID: UInt32)
    func cancelLatencyTest()
    func openEncoderPage()
}

public enum SystemPermission: Sendable { case camera, microphone }
