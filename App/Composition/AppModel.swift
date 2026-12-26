import AppKit
import AudioPipeline
import CaptureContracts
import CaptureSessionKit
import CoreBridge
import DeviceDiscovery
import EDIDDevices
import NDIBridge
import VideoPipeline
import WorkshopUI

/// Creates every module once and owns them for the life of the app.
@MainActor final class AppModel {
    let state = StudioState()
    let presenter: MetalVideoPresenter
    let workshop: EDIDWorkshopModel
    private let system: MacSystemServices
    private let coordinator: CaptureCoordinator
    private static let frameName = "MainWindow"
    private weak var window: NSWindow?
    private var observers: [any NSObjectProtocol] = []
    private var awake: (any NSObjectProtocol)?

    init() throws {
        presenter = try MetalVideoPresenter()
        workshop = EDIDWorkshopModel(service: SafeEDIDService(), codec: CoreEDIDCodec())
        let tester = FlashLatencyTester()
        system = MacSystemServices(tester: tester)
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "LowLatencyCapture")
        coordinator = CaptureCoordinator(
            state: state,
            catalog: MergedDeviceCatalog([USBDeviceCatalog(), NDICatalog()]),
            factories: [USBCaptureSourceFactory(), NDICaptureSourceFactory()],
            presenter: presenter,
            audio: CoreAudioEngine(),
            store: ProfileStore(url: folder.appendingPathComponent("Settings.json")),
            system: system,
            latencyProbe: tester.probe)
        if case .missing = NDICatalog.runtimeStatus { state.sourcesNote = "NDI is off: its library is not installed." }
        coordinator.launch()
        observe(NSApplication.didChangeScreenParametersNotification) { $0.updateDisplays() }
        updateDisplays()
    }

    func shutDown() async { await coordinator.shutDown() }

    func attach(to window: NSWindow) {
        guard window !== self.window else { return }
        self.window = window
        system.window = window
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = NSSize(width: 960, height: 600)
        // SwiftUI opens the window as tall as the screen. Later launches restore the user's own size.
        if !window.setFrameUsingName(Self.frameName) || window.frame.height > (window.screen?.visibleFrame.height ?? .infinity) {
            window.setContentSize(NSSize(width: 1440, height: 860))
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
        observe(NSWindow.willEnterFullScreenNotification, window) { $0.state.isFullScreen = true }
        observe(NSWindow.willExitFullScreenNotification, window) { $0.state.isFullScreen = false }
        observe(NSWindow.didChangeScreenNotification, window) { $0.updateDisplays() }
        state.isFullScreen = window.styleMask.contains(.fullScreen)
        updateDisplays()
    }

    /// The close button also decides whether Command-W works.
    func setClosable(_ closable: Bool) { window?.standardWindowButton(.closeButton)?.isEnabled = closable }

    /// A game played with a controller looks like an idle Mac, so the display would go to sleep.
    func keepAwake(_ playing: Bool) {
        if playing, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical],
                                                          reason: "Showing a capture card")
        } else if !playing, let token = awake {
            ProcessInfo.processInfo.endActivity(token)
            awake = nil
        }
    }

    private func updateDisplays() {
        state.displays = NSScreen.screens.compactMap { screen in
            screen.displayID.map { DisplayInfo(id: $0, name: screen.localizedName, refreshRate: Double(screen.maximumFramesPerSecond)) }
        }
        state.currentDisplayID = window?.screen?.displayID
    }

    private func observe(_ name: Notification.Name, _ object: AnyObject? = nil, _ body: @escaping @MainActor (AppModel) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        })
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
