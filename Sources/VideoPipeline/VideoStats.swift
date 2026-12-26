import CaptureContracts
import os

/// Events in the last second.
struct RateMeter {
    private var times: [Double] = []
    private var values: [Double?] = []

    mutating func add(_ time: Double, value: Double? = nil) {
        times.append(time)
        values.append(value)
        let expired = times.firstIndex { time - $0 <= 1 } ?? 0
        times.removeFirst(expired)
        values.removeFirst(expired)
    }

    func rate(at now: Double) -> Double {
        guard times.count > 1, let first = times.first, let last = times.last, now - last <= 1, last > first else { return 0 }
        return Double(times.count - 1) / (last - first)
    }

    func averageValue(at now: Double) -> Double {
        guard let last = times.last, now - last <= 1 else { return 0 }
        let present = values.compactMap { $0 }
        return present.isEmpty ? 0 : present.reduce(0, +) / Double(present.count)
    }
}

final class VideoStats: Sendable {
    private struct State {
        var captured = RateMeter()
        var presented = RateMeter()
        var age = RateMeter()
        var dropped = 0
        var repeated = 0
        var failures = 0
        var problem: String?
    }

    /// Half a second at 60 fps, so one bad frame is not a problem yet.
    static let failureLimit = 30

    private let state = OSAllocatedUnfairLock(initialState: State())

    func arrived(at time: Double) { state.withLock { $0.captured.add(time) } }
    func dropped() { state.withLock { $0.dropped += 1 } }
    func failed(_ message: String) {
        state.withLock {
            $0.dropped += 1
            $0.failures += 1
            if $0.failures >= Self.failureLimit { $0.problem = message }
        }
    }
    func succeeded() { state.withLock { $0.failures = 0; $0.problem = nil } }
    func repeated() { state.withLock { $0.repeated += 1 } }

    /// `arrival` is nil for a redraw or repeat, which must not count towards frame age.
    func presented(at time: Double, arrival: Double?) {
        state.withLock {
            $0.presented.add(time)
            if let arrival { $0.age.add(time, value: (time - arrival) * 1000) }
        }
    }

    func status(at now: Double) -> VideoStatus {
        state.withLock {
            var status = VideoStatus()
            status.captureFPS = $0.captured.rate(at: now)
            status.presentFPS = $0.presented.rate(at: now)
            status.dropped = $0.dropped
            status.repeated = $0.repeated
            status.problem = $0.problem
            status.frameAgeMilliseconds = $0.age.averageValue(at: now)
            return status
        }
    }
}
