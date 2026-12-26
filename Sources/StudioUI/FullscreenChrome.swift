import AppKit
import CaptureContracts
import SwiftUI

enum BarItem: Hashable {
    case device, format, displayMode, volume, stats, settings, exit
}

/// Fullscreen is only the picture. The bar leaves the view tree when idle so the video can be scanned out directly.
struct FullscreenChrome<Settings: View, Stats: View>: ViewModifier {
    let state: StudioState
    /// Changes when Tab is pressed, so the keyboard can bring the bar back.
    let revealRequests: Int
    let settings: Settings
    let stats: Stats

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var chrome = ChromeVisibility()
    @State private var isShown = false
    @State private var popover: BarItem?
    @State private var pointer: CGPoint?
    @FocusState private var focus: BarItem?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                // Hover also reports when views change under a resting pointer; only movement counts.
                guard state.isFullScreen, case .active(let location) = phase, location != pointer else { return }
                pointer = location
                chrome.activity(at: now)
            }
            .overlay(alignment: .topTrailing) {
                if state.isFullScreen && state.isStatsOverlayVisible {
                    stats
                        .frame(width: 280, height: 420)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .padding(12)
                }
            }
            .overlay(alignment: .bottom) {
                if state.isFullScreen && isShown {
                    bar.transition(.opacity)
                }
            }
            .task(id: chrome) {
                guard state.isFullScreen else { return }
                setShown(chrome.isVisible(at: now))
                guard let wait = chrome.timeUntilHidden(at: now) else { return }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                setShown(false)
                NSCursor.setHiddenUntilMouseMoves(true)
            }
            .onChange(of: state.isFullScreen, initial: true) { _, isFullScreen in
                chrome.reset()
                popover = nil
                pointer = nil
                isShown = false
                if isFullScreen { chrome.activity(at: now) }
            }
            .onChange(of: revealRequests) { chrome.activity(at: now) }
            .onChange(of: popover) { _, open in
                chrome.isPopoverOpen = open != nil
                if open == nil { chrome.activity(at: now) }
            }
            .onChange(of: focus) { _, focused in
                chrome.hasKeyboardFocus = focused != nil
                if focused == nil { chrome.activity(at: now) }
            }
            .onChange(of: voiceOverEnabled, initial: true) { _, isOn in chrome.isVoiceOverOn = isOn }
    }

    private func setShown(_ shown: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { isShown = shown }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            popoverButton(.device, title: state.selectedDevice?.name ?? "No device", symbol: "cable.connector", name: "Device") {
                devicePopover
            }
            popoverButton(.format, title: state.video.format?.shortName ?? "Format", symbol: "rectangle.on.rectangle", name: "Format") {
                Form {
                    ResolutionControls(state: state)
                    ScalingPicker(state: state)
                }
            }
            popoverButton(.displayMode, title: DeviceText.displayMode(state.video.displayMode),
                          symbol: state.willJudder ? "exclamationmark.triangle" : "display",
                          name: state.willJudder ? "Display mode, judder warning" : "Display mode") {
                Form {
                    DisplayModeControls(state: state)
                    FilterPicker(state: state)
                }
            }
            Divider().frame(height: 20)
            popoverButton(.volume, title: state.audio.volumeText,
                          symbol: state.audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", name: "Volume") {
                Form {
                    LabeledContent("Volume") { VolumeSlider(state: state) }
                    Toggle("Mute", isOn: state.audioBinding(\.isMuted))
                    OutputPicker(state: state)
                    AudioFormatRows(state: state)
                }
            }
            Button { state.isStatsOverlayVisible.toggle() } label: {
                Label("Stats", systemImage: "chart.xyaxis.line").labelStyle(.iconOnly)
            }
            .focused($focus, equals: .stats)
            .help("Stats (S)")
            .accessibilityValue(state.isStatsOverlayVisible ? "Shown" : "Hidden")
            popoverButton(.settings, title: nil, symbol: "gearshape", name: "Settings") { settings }
            Button { state.actions?.toggleFullScreen() } label: {
                Label("Leave fullscreen", systemImage: "arrow.down.right.and.arrow.up.left").labelStyle(.iconOnly)
            }
            .focused($focus, equals: .exit)
            .help("Leave fullscreen (Esc)")
        }
        .lineLimit(1)
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .onHover { chrome.isHovered = $0 }
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player controls")
    }

    private func popoverButton<Content: View>(_ item: BarItem, title: String?, symbol: String, name: String,
                                              @ViewBuilder content: @escaping () -> Content) -> some View {
        Button { popover = popover == item ? nil : item } label: {
            if let title {
                Label(title, systemImage: symbol).labelStyle(.titleAndIcon)
            } else {
                Label(name, systemImage: symbol).labelStyle(.iconOnly)
            }
        }
        .focused($focus, equals: item)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(title ?? "")
        .popover(isPresented: Binding(get: { popover == item }, set: { if !$0 && popover == item { popover = nil } }),
                 arrowEdge: .top) {
            // Grouped forms have no height of their own in a popover, so only the inspector uses them.
            if item == .settings {
                content().frame(width: 340, height: 460)
            } else {
                content().padding(16).frame(width: 340)
            }
        }
    }

    private var devicePopover: some View {
        Form {
            Picker("Device", selection: Binding(get: { state.selectedDeviceID }, set: { id in
                if let id { state.actions?.select(id) }
            })) {
                if state.selectedDevice == nil { Text("None").tag(state.selectedDeviceID) }
                ForEach(state.devices) { Text($0.name).tag(DeviceID?.some($0.id)) }
            }
            if let device = state.selectedDevice {
                ForEach(DeviceText.warnings(device), id: \.self) { StatusLabel(severity: .warning, text: $0) }
            }
            if !state.profiles.isEmpty {
                Picker("Profile", selection: Binding(get: { state.activeProfileID }, set: { id in
                    if let id { state.actions?.selectProfile(id) }
                })) {
                    if !state.profiles.contains(where: { $0.id == state.activeProfileID }) {
                        Text("None").tag(state.activeProfileID)
                    }
                    ForEach(state.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                }
            }
            Button("Rescan") { state.actions?.rescan() }.disabled(state.isScanning)
        }
    }
}
