import CoreMedia
import CoreVideo
import Foundation

public struct CapturedFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    /// Seconds on the host clock (CACurrentMediaTime base) when the app received the frame.
    public let arrivalTime: Double
    /// Seconds on the host clock from the source's own timestamp. Nil when the source has no usable clock.
    public let sourceTime: Double?
    public let sequence: UInt64
    public init(pixelBuffer: CVPixelBuffer, arrivalTime: Double, sourceTime: Double?, sequence: UInt64) {
        self.pixelBuffer = pixelBuffer; self.arrivalTime = arrivalTime; self.sourceTime = sourceTime; self.sequence = sequence
    }
}

/// Receives frames on the capture thread. Must return quickly and never block.
public protocol FrameSink: AnyObject, Sendable {
    func receive(_ frame: CapturedFrame)
}

/// Receives audio that arrives with the video (NDI). USB cards use their own Core Audio device instead.
public protocol AudioSink: AnyObject, Sendable {
    /// Interleaved float samples in WAVE channel order (L R C LFE Ls Rs Lrs Rrs).
    func receive(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double)
}

public enum CaptureEvent: Sendable, Equatable {
    case started(VideoFormat)
    /// The source is open but no frame arrived for the timeout. No signal and HDCP look the same from here.
    case noPicture
    case pictureRestored
    case disconnected
    /// Another app changed the format of the shared device.
    case formatChangedByOtherApp(VideoFormat)
    case failed(CaptureError)
}

public enum CaptureError: Error, Sendable, Equatable {
    case permissionDenied
    case deviceNotFound
    case deviceBusy
    case formatNotSupported
    case runtimeMissing(String)
    case system(String)
}

public protocol CaptureSource: AnyObject, Sendable {
    var descriptor: DeviceDescriptor { get }
    var events: AsyncStream<CaptureEvent> { get }
    func start(format: VideoFormat, video: any FrameSink, audio: (any AudioSink)?) async throws
    func stop() async
}

/// Turns a descriptor into a running source. One implementation per DeviceKind.
public protocol CaptureSourceFactory: Sendable {
    var kind: DeviceKind { get }
    func makeSource(for device: DeviceDescriptor) throws -> any CaptureSource
}
