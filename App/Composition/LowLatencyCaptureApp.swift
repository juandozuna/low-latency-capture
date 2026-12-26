import CaptureContracts
import NDIBridge
import StudioUI
import SwiftUI
import WorkshopUI

@main struct LowLatencyCaptureApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Low Latency Capture", id: "main") {
            switch delegate.model {
            case .success(let model): MainView(model: model)
            case .failure(let error):
                ContentUnavailableView("The app can't show video on this Mac", systemImage: "display.trianglebadge.exclamationmark",
                                       description: Text(error.localizedDescription))
                    .frame(minWidth: 480, minHeight: 320)
            }
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            StudioCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About Low Latency Capture") { openWindow(id: "about") }
            }
        }
        Window("About Low Latency Capture", id: "about") { AboutView() }
            .windowResizability(.contentSize)
    }
}

private struct MainView: View {
    let model: AppModel
    @State private var isWorkshopOpen = false

    var body: some View {
        @Bindable var state = model.state
        StudioView(state: state, isWorkshopOpen: $isWorkshopOpen) {
            VideoStage(video: model.presenter.view)
        } edidInspector: {
            EDIDInspectorView(model: model.workshop) { isWorkshopOpen = true }
        } statsInspector: {
            StatsInspectorView(state: state)
        } statsOverlay: {
            StatsOverlayView(state: state)
        } workshop: {
            EDIDWorkshopView(model: model.workshop) { isWorkshopOpen = false }
        }
        .background(WindowReader { model.attach(to: $0) })
        .onChange(of: state.selectedDevice, initial: true) { _, device in model.workshop.setDevice(device) }
        .onChange(of: state.phase, initial: true) { _, phase in model.keepAwake(phase == .playing) }
        .onChange(of: model.workshop.isWriting) { _, isWriting in model.setClosable(!isWriting) }
        .alert("Something needs your attention", isPresented: Binding(
            get: { state.notice != nil }, set: { if !$0 { state.notice = nil } }
        )) {
            Button("OK") { state.notice = nil }
        } message: {
            Text(state.notice ?? "")
        }
    }
}

/// Hosts the one video view the app owns, so SwiftUI can remove and re-create this wrapper freely.
private struct VideoStage: NSViewRepresentable {
    let video: NSView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard video.superview !== container else { return }
        video.removeFromSuperview()
        video.frame = container.bounds
        video.autoresizingMask = [.width, .height]
        container.addSubview(video)
    }
}

private struct WindowReader: NSViewRepresentable {
    let found: @MainActor (NSWindow) -> Void

    final class Probe: NSView {
        var found: (@MainActor (NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.found = found
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

private struct AboutView: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Low Latency Capture").font(.title2.bold())
            Text("Version \(version)").foregroundStyle(.secondary)
            Divider()
            Text(NDIAttribution.trademark)
            Link("ndi.video", destination: NDIAttribution.websiteURL)
            switch NDICatalog.runtimeStatus {
            case .available(let version): Text("NDI library: \(version)").foregroundStyle(.secondary)
            case .missing: Text("NDI library not installed. NDI sources are off.").foregroundStyle(.secondary)
            }
            Divider()
            Text("EDID writing for MS2109 cards uses methods from ms-tools (MIT, Bertold Van den Bergh) and ms21xx-edid (BSD-2-Clause, Simon Peter).")
                .fixedSize(horizontal: false, vertical: true)
            if let licenses = Bundle.main.url(forResource: "Licenses", withExtension: "txt") {
                Button("Show licences") { NSWorkspace.shared.open(licenses) }
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 420, alignment: .leading)
    }
}
