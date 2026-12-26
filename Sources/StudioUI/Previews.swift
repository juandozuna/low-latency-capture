#if DEBUG
import CaptureContracts
import SwiftUI

/// Stands in for the app coordinator in previews only.
@MainActor private final class PreviewActions: StudioActions {
    let state = StudioState()

    init(phase: StagePhase, microphone: PermissionState = .granted, fullScreen: Bool = false) {
        let pixelFormat: UInt32 = 0x34323076 // 420v
        let formats = [(1920, 1080), (1280, 720)].flatMap { size in
            [60.0, 30.0].map { VideoFormat(width: size.0, height: size.1, frameRate: $0, pixelFormat: pixelFormat, codec: .mjpeg) }
        }
        let card = DeviceDescriptor(
            id: DeviceID(rawValue: "preview"), kind: .usb, name: "USB3.0 HD Video Capture",
            usb: USBIdentity(vendorID: 0xeba4, productID: 0x7588, locationID: 0), linkSpeed: 480_000_000,
            wireFormats: [WireFormat(codec: .mjpeg, width: 1920, height: 1080, frameRates: [60, 30])],
            formats: formats, audioDeviceUID: "card", audioInputChannels: 2,
            edidSupport: .readOnly(reason: "No known write method"), warnings: [.compressedOnly])
        if phase != .noDevice {
            state.devices = [card]
            state.selectedDeviceID = card.id
        }
        state.phase = phase
        state.microphonePermission = microphone
        state.isFullScreen = fullScreen
        state.video.format = formats[0]
        state.displays = [DisplayInfo(id: 1, name: "LG HDR WFHD", refreshRate: 75), DisplayInfo(id: 2, name: "Built-in display", refreshRate: 120)]
        state.currentDisplayID = 1
        state.audioDevices = [AudioDevice(uid: "out", name: "AIR 192 4", inputChannels: 0, outputChannels: 2, sampleRate: 48_000, bufferFrameRange: 64...1024)]
        var audio = AudioStatus()
        audio.isRunning = true
        audio.format = .pcm(channels: 2)
        audio.sampleRate = 48_000
        audio.peaks = [0.5, 0.4]
        audio.latencyMilliseconds = 6
        state.audioStatus = audio
        state.profiles = [DeviceProfile(name: "Default")]
        state.activeProfileID = state.profiles[0].id
        state.actions = self
    }

    func rescan() {}
    func select(_ id: DeviceID) { state.selectedDeviceID = id }
    func setVideo(_ settings: VideoSettings) { state.video = settings }
    func setAudio(_ settings: AudioSettings) { state.audio = settings }
    func requestCameraPermission() { state.phase = .connecting }
    func requestMicrophonePermission() { state.microphonePermission = .granted }
    func openSystemSettings(for permission: SystemPermission) {}
    func reclaimFormat() { state.phase = .playing }
    func retry() { state.phase = .playing }
    func toggleFullScreen() { state.isFullScreen.toggle() }
    func saveProfile(named: String) { state.profiles.append(DeviceProfile(name: named, video: state.video, audio: state.audio)) }
    func selectProfile(_ id: UUID) { state.activeProfileID = id }
    func deleteProfile(_ id: UUID) { state.profiles.removeAll { $0.id == id } }
    func resetToDefaults() { state.video = VideoSettings(); state.audio = AudioSettings() }
    func runLatencyTest(on displayID: UInt32) {}
    func cancelLatencyTest() {}
    func openEncoderPage() {}
}

private struct PreviewWindow: View {
    // `StudioState.actions` is weak, so the mock has to be held here.
    @State private var mock: PreviewActions
    @State private var isWorkshopOpen = false

    init(_ phase: StagePhase, microphone: PermissionState = .granted, fullScreen: Bool = false) {
        _mock = State(initialValue: PreviewActions(phase: phase, microphone: microphone, fullScreen: fullScreen))
    }

    var body: some View {
        StudioView(state: mock.state, isWorkshopOpen: $isWorkshopOpen) {
            Color.indigo.aspectRatio(16 / 9, contentMode: .fit)
        } edidInspector: {
            Text("EDID")
        } statsInspector: {
            Text("Stats")
        } statsOverlay: {
            Text("Overlay")
        } workshop: {
            Text("Workshop")
        }
        .frame(width: 1100, height: 700)
    }
}

#Preview("Playing") { PreviewWindow(.playing) }
#Preview("Fullscreen") { PreviewWindow(.playing, fullScreen: true) }
#Preview("No device") { PreviewWindow(.noDevice) }
#Preview("Camera needed") { PreviewWindow(.cameraPermission(.notDetermined)) }
#Preview("Camera denied") { PreviewWindow(.cameraPermission(.denied)) }
#Preview("Microphone denied") { PreviewWindow(.playing, microphone: .denied) }
#Preview("Connecting") { PreviewWindow(.connecting) }
#Preview("No picture") { PreviewWindow(.noPicture) }
#Preview("Unplugged") { PreviewWindow(.unplugged(deviceName: "USB3.0 HD Video Capture")) }
#Preview("In use elsewhere") {
    PreviewWindow(.inUseElsewhere(current: VideoFormat(width: 1280, height: 720, frameRate: 30, pixelFormat: 0x34323076, codec: .mjpeg)))
}
#Preview("Failed") { PreviewWindow(.failed(message: "The device stopped responding.")) }
#endif
