#if DEBUG
import CaptureContracts
import SwiftUI

private final class PreviewService: EDIDService {
    let failWrites: Bool
    init(failWrites: Bool = false) { self.failWrites = failWrites }
    var allowsExperimentalWrites: Bool {
        get { false }
        set {}
    }

    private static let backup = EDIDBackup(date: Date(timeIntervalSince1970: 1_700_000_000), deviceLabel: "Example device",
                                           imageURL: URL(fileURLWithPath: "/dev/null"), sha256: "", edid: Data(count: 256))

    func currentEDID(of device: DeviceDescriptor) async throws -> Data { Data(count: 256) }
    func backups(for device: DeviceDescriptor) async -> [EDIDBackup] { [Self.backup] }
    func damagedBackupFiles() async -> [URL] { [] }
    func backUp(_ device: DeviceDescriptor) async throws -> EDIDBackup { Self.backup }
    func write(_ edid: Data, to device: DeviceDescriptor, typedConfirmation: String?, progress: @escaping @Sendable (Double) -> Void) async throws {
        if failWrites { throw EDIDWriteError.verifyFailed(restore: Self.backup) }
    }
    func restore(_ backup: EDIDBackup, to device: DeviceDescriptor, typedConfirmation: String?, progress: @escaping @Sendable (Double) -> Void) async throws {}
}

private struct PreviewCodec: EDIDCodec {
    func summarize(_ data: Data) -> EDIDSummary {
        EDIDSummary(name: "Capture", manufacturer: "Example", modes: ["1920 x 1080 at 60 Hz"],
                    audio: ["PCM, 2 channels, up to 48 kHz"], supportsHDR10: false, issues: [])
    }
    func build(_ choice: EDIDChoice, name: String) throws -> Data { Data(repeating: 1, count: 8) }
    func diff(_ before: Data, _ after: Data) -> [ByteChange] {
        (0..<8).map { ByteChange(offset: $0, before: 0, after: 1) }
    }
}

@MainActor private func previewModel(_ support: EDIDSupport, kind: DeviceKind = .usb, failWrites: Bool = false) -> EDIDWorkshopModel {
    let model = EDIDWorkshopModel(service: PreviewService(failWrites: failWrites), codec: PreviewCodec())
    model.setDevice(DeviceDescriptor(id: DeviceID(rawValue: "preview"), kind: kind, name: "Example device",
                                     audioInputChannels: 2, edidSupport: support))
    return model
}

@MainActor private func previewState() -> StudioState {
    let state = StudioState()
    state.phase = .playing
    state.displays = [DisplayInfo(id: 1, name: "Built-in display", refreshRate: 120)]
    state.latencyTest = .done(LatencyResult(medianMilliseconds: 78, minimumMilliseconds: 74, maximumMilliseconds: 83, samples: 20))
    let start = Date()
    state.stats = (0..<60).map { second in
        var video = VideoStatus()
        video.captureFPS = 60
        video.presentFPS = 60
        video.frameAgeMilliseconds = 17 + Double(second % 4)
        var audio = AudioStatus()
        audio.isRunning = true
        audio.latencyMilliseconds = 8
        audio.clockDriftPPM = Double(second % 7) - 3
        return StatsSample(time: start.addingTimeInterval(Double(second)), video: video, audio: audio)
    }
    return state
}

#Preview("Workshop, writable") {
    EDIDWorkshopView(model: previewModel(.writable(.ms2109EEPROM)), close: {}).frame(width: 560, height: 720)
}
#Preview("Workshop, experimental") {
    EDIDWorkshopView(model: previewModel(.experimental(.ms2130Flash, risk: "The EDID is inside the firmware.")), close: {})
        .frame(width: 560, height: 720)
}
#Preview("Workshop, read-only, dark") {
    EDIDWorkshopView(model: previewModel(.readOnly(reason: "There is no known way to write it.")), close: {})
        .frame(width: 560, height: 720)
        .preferredColorScheme(.dark)
}
#Preview("Inspector, NDI") {
    EDIDInspectorView(model: previewModel(.managedByEncoder(URL(string: "http://encoder.local")), kind: .ndi), openWorkshop: {})
        .frame(width: 320, height: 300)
}
#Preview("Stats") {
    StatsInspectorView(state: previewState()).frame(width: 320, height: 800)
}
#Preview("Overlay") {
    StatsOverlayView(state: previewState()).padding().background(.black)
}
#endif
