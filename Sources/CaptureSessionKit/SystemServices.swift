import CaptureContracts

/// The parts of macOS the coordinator needs, behind a protocol so tests can replace them.
@MainActor public protocol SystemServices: AnyObject {
    func permission(_ kind: SystemPermission) -> PermissionState
    func requestPermission(_ kind: SystemPermission) async -> PermissionState
    func openSettings(for kind: SystemPermission)
    func toggleFullScreen()
    func openEncoderPage(for device: DeviceDescriptor)
    func runLatencyTest(on displayID: UInt32, samples: Int) async throws -> LatencyResult
}
