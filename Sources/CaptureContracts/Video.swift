import AppKit

public struct VideoStatus: Sendable, Equatable {
    public var captureFPS: Double = 0
    public var presentFPS: Double = 0
    public var dropped: Int = 0
    public var repeated: Int = 0
    /// Milliseconds from the frame reaching the app to it being shown. Excludes card and USB delay.
    public var frameAgeMilliseconds: Double = 0
    /// Set while frames arrive but can't be drawn.
    public var problem: String?
    public init() {}
}

/// Owns the Metal view. Frames enter through `sink`, any thread.
@MainActor public protocol VideoPresenter: AnyObject {
    var view: NSView { get }
    nonisolated var sink: any FrameSink { get }
    func apply(_ settings: VideoSettings)
    /// Keeps showing the last frame, dimmed. Used while a card is unplugged.
    func setFrozen(_ frozen: Bool)
    /// Drops the last frame and shows black.
    func clear()
    nonisolated func status() -> VideoStatus
}

public struct LatencyResult: Sendable, Equatable {
    public var medianMilliseconds: Double
    public var minimumMilliseconds: Double
    public var maximumMilliseconds: Double
    public var samples: Int
    public init(medianMilliseconds: Double, minimumMilliseconds: Double, maximumMilliseconds: Double, samples: Int) {
        self.medianMilliseconds = medianMilliseconds; self.minimumMilliseconds = minimumMilliseconds
        self.maximumMilliseconds = maximumMilliseconds; self.samples = samples
    }
}

public enum LatencyTestError: Error, Sendable, Equatable {
    /// The flash was never seen, so the chosen display is probably not connected to the card.
    case flashNotSeen
    case displayNotFound
    case cancelled
}

/// Flashes a window on a display that feeds the card and times when the flash comes back through capture.
@MainActor public protocol LatencyTester: AnyObject {
    /// Feed every captured frame here while a test runs.
    nonisolated var probe: any FrameSink { get }
    func run(on screen: NSScreen, samples: Int) async throws -> LatencyResult
}
