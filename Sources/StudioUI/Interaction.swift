import AppKit

enum Shortcut: Equatable {
    case toggleFullScreen, toggleStats, toggleMute, volumeUp, volumeDown, escape, openInspector
}

struct ShortcutContext: Equatable {
    var isTextEditing = false
    /// A focused list, slider or menu uses the arrow keys itself.
    var arrowsBelongToControl = false
    var isFullScreen = false
    var isWorkshopOpen = false
    var isInspectorShown = false
    var canEnterFullScreen = false
}

enum KeyCode {
    static let tab: UInt16 = 48
    static let escape: UInt16 = 53
    static let downArrow: UInt16 = 125
    static let upArrow: UInt16 = 126
}

enum ShortcutResolver {
    static func resolve(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                        isRepeat: Bool, context: ShortcutContext) -> Shortcut? {
        let held = modifiers.intersection([.command, .control, .option, .shift])
        if held == .command, characters == "," { return .openInspector }
        guard held.subtracting(.shift).isEmpty, !context.isTextEditing else { return nil }

        switch keyCode {
        case KeyCode.upArrow, KeyCode.downArrow:
            // In fullscreen the window's controls are hidden, so none of them can be using the arrows.
            guard context.isFullScreen || !(context.arrowsBelongToControl || context.isWorkshopOpen) else { return nil }
            return keyCode == KeyCode.upArrow ? .volumeUp : .volumeDown
        case KeyCode.escape:
            let closesSomething = context.isFullScreen || context.isWorkshopOpen || context.isInspectorShown
            return closesSomething && !isRepeat ? .escape : nil
        default:
            break
        }

        guard !isRepeat else { return nil }
        switch characters?.lowercased() {
        case "f": return context.isFullScreen || context.canEnterFullScreen ? .toggleFullScreen : nil
        case "s": return .toggleStats
        case "m": return .toggleMute
        default: return nil
        }
    }
}

/// When the fullscreen bar is on screen.
struct ChromeVisibility: Equatable {
    static let idleDelay: TimeInterval = 2
    /// Mouse events closer together than this do not restart the countdown.
    static let coalescing: TimeInterval = 0.2

    private(set) var lastActivity: TimeInterval?
    var isPopoverOpen = false
    var hasKeyboardFocus = false
    var isHovered = false
    var isVoiceOverOn = false

    var isPinned: Bool { isPopoverOpen || hasKeyboardFocus || isHovered || isVoiceOverOn }

    mutating func activity(at now: TimeInterval) {
        if let lastActivity, now - lastActivity < Self.coalescing { return }
        lastActivity = now
    }

    mutating func reset() {
        lastActivity = nil
        isPopoverOpen = false
        hasKeyboardFocus = false
        isHovered = false
    }

    func isVisible(at now: TimeInterval) -> Bool {
        if isPinned { return true }
        guard let lastActivity else { return false }
        return now - lastActivity < Self.idleDelay
    }

    /// Seconds until the bar should be checked again. Nil while it is pinned or already hidden.
    func timeUntilHidden(at now: TimeInterval) -> TimeInterval? {
        guard !isPinned, isVisible(at: now), let lastActivity else { return nil }
        return lastActivity + Self.idleDelay - now
    }
}
