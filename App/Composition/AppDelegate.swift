import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) lazy var model: Result<AppModel, any Error> = Result { try AppModel() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard case .success(let model) = model else { return .terminateNow }
        if model.workshop.isWriting {
            let alert = NSAlert()
            alert.messageText = "An EDID write is in progress"
            alert.informativeText = "Quitting now can leave the card with half an EDID. Wait until the write has been verified."
            alert.runModal()
            return .terminateCancel
        }
        Task {
            await model.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
