import CaptureContracts
import os

/// Sends frames to the presenter and, while a latency test runs, to the test probe.
final class FrameTee: FrameSink {
    private let main: any FrameSink
    private let probe = OSAllocatedUnfairLock<(any FrameSink)?>(uncheckedState: nil)

    init(main: any FrameSink) { self.main = main }

    func setProbe(_ sink: (any FrameSink)?) { probe.withLockUnchecked { $0 = sink } }

    func receive(_ frame: CapturedFrame) {
        main.receive(frame)
        probe.withLockUnchecked { $0 }?.receive(frame)
    }
}
