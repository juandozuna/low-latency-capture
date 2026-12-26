import AppKit
import SwiftUI

/// SwiftUI key handlers need focus, and the picture has none, so keys are watched at the window.
struct KeyMonitor: NSViewRepresentable {
    var context: () -> ShortcutContext
    var perform: (Shortcut) -> Void
    var reveal: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handler = self
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stop()
    }

    final class MonitorView: NSView {
        var handler: KeyMonitor?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Returns nil when the key was used. Sheets and popovers are other windows and keep their keys.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, let handler else { return event }
            if event.keyCode == KeyCode.tab { handler.reveal() }
            var context = handler.context()
            context.isTextEditing = window.firstResponder is NSText
            context.arrowsBelongToControl = window.firstResponder is NSControl
            guard let shortcut = ShortcutResolver.resolve(
                characters: event.charactersIgnoringModifiers, keyCode: event.keyCode,
                modifiers: event.modifierFlags, isRepeat: event.isARepeat, context: context)
            else { return event }
            handler.perform(shortcut)
            return nil
        }
    }
}
