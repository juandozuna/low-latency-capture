import SwiftUI

struct StudioCommandTarget {
    var isFullScreen: Bool
    var canEnterFullScreen: Bool
    var isMuted: Bool
    var perform: (Shortcut) -> Void
}

private struct StudioCommandTargetKey: FocusedValueKey {
    typealias Value = StudioCommandTarget
}

extension FocusedValues {
    var studioCommandTarget: StudioCommandTarget? {
        get { self[StudioCommandTargetKey.self] }
        set { self[StudioCommandTargetKey.self] = newValue }
    }
}

/// Menu bar items for the focused `StudioView`. Single-letter keys are left off so menus never steal typing.
public struct StudioCommands: Commands {
    @FocusedValue(\.studioCommandTarget) private var target

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            item("Show Inspector", .openInspector).keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("Playback") {
            item(target?.isFullScreen == true ? "Leave Fullscreen" : "Play Fullscreen", .toggleFullScreen)
                .disabled(target?.isFullScreen != true && target?.canEnterFullScreen != true)
            item("Show or Hide Stats", .toggleStats)
            Divider()
            item(target?.isMuted == true ? "Unmute" : "Mute", .toggleMute)
            item("Volume Up", .volumeUp)
            item("Volume Down", .volumeDown)
        }
    }

    private func item(_ title: String, _ shortcut: Shortcut) -> some View {
        Button(title) { target?.perform(shortcut) }.disabled(target == nil)
    }
}
