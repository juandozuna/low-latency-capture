import CaptureContracts
import os

/// One slot, newest frame wins.
final class FrameMailbox: Sendable {
    private let slot = OSAllocatedUnfairLock<CapturedFrame?>(initialState: nil)

    /// True when an undrawn frame was replaced.
    @discardableResult func put(_ frame: CapturedFrame) -> Bool {
        slot.withLock { current in
            let replaced = current != nil
            current = frame
            return replaced
        }
    }

    func take() -> CapturedFrame? {
        slot.withLock { current in
            defer { current = nil }
            return current
        }
    }

    var hasFrame: Bool { slot.withLock { $0 != nil } }
}
