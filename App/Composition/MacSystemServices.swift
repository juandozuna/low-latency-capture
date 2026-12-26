import AppKit
import AVFoundation
import CaptureContracts
import CaptureSessionKit
import VideoPipeline

@MainActor final class MacSystemServices: SystemServices {
    weak var window: NSWindow?
    private let tester: FlashLatencyTester

    init(tester: FlashLatencyTester) { self.tester = tester }

    func permission(_ kind: SystemPermission) -> PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: kind.mediaType) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    func requestPermission(_ kind: SystemPermission) async -> PermissionState {
        await AVCaptureDevice.requestAccess(for: kind.mediaType) ? .granted : .denied
    }

    func openSettings(for kind: SystemPermission) {
        let pane = kind == .camera ? "Privacy_Camera" : "Privacy_Microphone"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    func toggleFullScreen() { window?.toggleFullScreen(nil) }

    func openEncoderPage(for device: DeviceDescriptor) {
        if case .managedByEncoder(let url?) = device.edidSupport { NSWorkspace.shared.open(url) }
    }

    func runLatencyTest(on displayID: UInt32, samples: Int) async throws -> LatencyResult {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else { throw LatencyTestError.displayNotFound }
        return try await tester.run(on: screen, samples: samples)
    }
}

private extension SystemPermission {
    var mediaType: AVMediaType { self == .camera ? .video : .audio }
}
