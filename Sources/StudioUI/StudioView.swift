import CaptureContracts
import SwiftUI

/// The main window. `stage` is the video view; it keeps its identity in and out of fullscreen
/// and is removed only while the workshop is open.
public struct StudioView<Stage: View, EDIDInspector: View, StatsInspector: View, StatsOverlay: View, Workshop: View>: View {
    private let state: StudioState
    @Binding private var isWorkshopOpen: Bool
    private let stage: Stage
    private let edidInspector: EDIDInspector
    private let statsInspector: StatsInspector
    private let statsOverlay: StatsOverlay
    private let workshop: Workshop

    @State private var columns = NavigationSplitViewVisibility.all
    @State private var isInspectorShown = true
    @State private var tab = InspectorTab.video
    @State private var revealRequests = 0

    public init(state: StudioState, isWorkshopOpen: Binding<Bool>,
                @ViewBuilder stage: () -> Stage,
                @ViewBuilder edidInspector: () -> EDIDInspector,
                @ViewBuilder statsInspector: () -> StatsInspector,
                @ViewBuilder statsOverlay: () -> StatsOverlay,
                @ViewBuilder workshop: () -> Workshop) {
        self.state = state
        _isWorkshopOpen = isWorkshopOpen
        self.stage = stage()
        self.edidInspector = edidInspector()
        self.statsInspector = statsInspector()
        self.statsOverlay = statsOverlay()
        self.workshop = workshop()
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { state.isFullScreen ? .detailOnly : columns },
            set: { if !state.isFullScreen { columns = $0 } }
        )) {
            Sidebar(state: state)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            centre
                .modifier(FullscreenChrome(state: state, revealRequests: revealRequests,
                                           settings: inspectorPanel, stats: statsOverlay))
                .ignoresSafeArea(edges: state.isFullScreen ? .all : [])
                .navigationTitle(DeviceText.title(device: state.selectedDevice, phase: state.phase))
                .navigationSubtitle(DeviceText.summary(device: state.selectedDevice, phase: state.phase,
                                                       video: state.video, audio: state.audioStatus.format))
                .toolbar { toolbar }
                .toolbar(state.isFullScreen ? .hidden : .automatic, for: .windowToolbar)
                .inspector(isPresented: Binding(
                    get: { isInspectorShown && !state.isFullScreen },
                    set: { if !state.isFullScreen { isInspectorShown = $0 } }
                )) {
                    inspectorPanel.inspectorColumnWidth(min: 280, ideal: 320, max: 400)
                }
        }
        .background(KeyMonitor(context: { shortcutContext }, perform: perform, reveal: { revealRequests += 1 }))
        .focusedSceneValue(\.studioCommandTarget, StudioCommandTarget(
            isFullScreen: state.isFullScreen, canEnterFullScreen: canEnterFullScreen,
            isMuted: state.audio.isMuted, perform: perform))
        .onChange(of: isWorkshopOpen) { _, isOpen in
            // The workshop can be opened from the fullscreen settings popover, where it has no room.
            if isOpen && state.isFullScreen { state.actions?.toggleFullScreen() }
        }
        // No minimum size here: around a split view it sends AppKit's layout into an endless loop. The window sets it.
    }

    private var inspectorPanel: InspectorPanel<EDIDInspector, StatsInspector> {
        InspectorPanel(state: state, tab: $tab, edid: edidInspector, stats: statsInspector)
    }

    @ViewBuilder private var centre: some View {
        if isWorkshopOpen && !state.isFullScreen {
            Color(nsColor: .windowBackgroundColor).overlay { workshop }
        } else {
            // Overlays never affect the size. In a ZStack the message texts would set the window's minimum height.
            Color.black
                .overlay { stage }
                .overlay { StageOverlay(state: state) }
                .overlay(alignment: .bottom) {
                    if !state.isFullScreen { MicrophoneBanner(state: state) }
                }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Display mode", selection: state.videoBinding(\.displayMode)) {
                Text("Lowest latency (may tear)").tag(DisplayMode.lowestLatency)
                Text("Smooth (V-Sync)").tag(DisplayMode.smooth)
            }
            .pickerStyle(.menu)
            .help("Display mode")
            MuteButton(state: state)
            VolumeSlider(state: state).frame(width: 96)
            Button { state.actions?.toggleFullScreen() } label: {
                Label("Play fullscreen", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canEnterFullScreen)
            .help("Play fullscreen (F)")
            Button { isInspectorShown.toggle() } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .help("Show or hide the inspector")
            .accessibilityValue(isInspectorShown ? "Shown" : "Hidden")
        }
    }

    private var canEnterFullScreen: Bool { state.phase == .playing }

    private var shortcutContext: ShortcutContext {
        ShortcutContext(isFullScreen: state.isFullScreen, isWorkshopOpen: isWorkshopOpen,
                        isInspectorShown: isInspectorShown, canEnterFullScreen: canEnterFullScreen)
    }

    private func perform(_ shortcut: Shortcut) {
        switch shortcut {
        case .toggleFullScreen:
            state.actions?.toggleFullScreen()
        case .toggleStats:
            if state.isFullScreen {
                state.isStatsOverlayVisible.toggle()
            } else if isInspectorShown && tab == .stats {
                isInspectorShown = false
            } else {
                tab = .stats
                isInspectorShown = true
            }
        case .toggleMute:
            state.actions?.setAudio(state.audio.togglingMute())
        case .volumeUp:
            state.actions?.setAudio(state.audio.adjustingVolume(by: AudioSettings.volumeStep))
        case .volumeDown:
            state.actions?.setAudio(state.audio.adjustingVolume(by: -AudioSettings.volumeStep))
        case .escape:
            if state.isFullScreen {
                state.actions?.toggleFullScreen()
            } else if isWorkshopOpen {
                isWorkshopOpen = false
            } else {
                isInspectorShown = false
            }
        case .openInspector:
            if state.isFullScreen { state.actions?.toggleFullScreen() }
            isInspectorShown = true
        }
    }
}
