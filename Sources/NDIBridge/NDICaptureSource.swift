import CNDI
import CaptureContracts
import CoreVideo
import Foundation
import QuartzCore

public struct NDICaptureSourceFactory: CaptureSourceFactory {
    public var kind: DeviceKind { .ndi }

    private let receiverName: String
    private let audioFullScale: Float
    private let runtime: NDIRuntime
    private let webControl: NDIWebControlStore

    /// `audioFullScale` is the NDI sample level played as 0 dBFS. NDI puts 1.0 at -20 dBFS (SMPTE), hence 10.
    public init(receiverName: String = "Low Latency Capture", audioFullScale: Float = 10) {
        self.init(receiverName: receiverName, audioFullScale: audioFullScale, runtime: .shared, webControl: .shared)
    }

    init(receiverName: String, audioFullScale: Float, runtime: NDIRuntime, webControl: NDIWebControlStore) {
        self.receiverName = receiverName
        self.audioFullScale = audioFullScale
        self.runtime = runtime
        self.webControl = webControl
    }

    public func makeSource(for device: DeviceDescriptor) throws -> any CaptureSource {
        guard device.kind == .ndi else { throw CaptureError.deviceNotFound }
        _ = try runtime.requireLibrary()
        return NDICaptureSource(descriptor: device, receiverName: receiverName, gain: 1 / audioFullScale,
                                runtime: runtime, webControl: webControl)
    }
}

/// Receives one NDI source. Use once: after `stop` make a new one.
public final class NDICaptureSource: CaptureSource, @unchecked Sendable {
    public let events: AsyncStream<CaptureEvent>
    private let eventSink: AsyncStream<CaptureEvent>.Continuation

    private let initialDescriptor: DeviceDescriptor
    private let receiverName: String
    private let gain: Float
    private let runtime: NDIRuntime
    private let webControl: NDIWebControlStore

    private let lock = NSLock()
    private var session: NDIReceiveSession?
    private var used = false

    init(descriptor: DeviceDescriptor, receiverName: String, gain: Float, runtime: NDIRuntime, webControl: NDIWebControlStore) {
        initialDescriptor = descriptor
        self.receiverName = receiverName
        self.gain = gain
        self.runtime = runtime
        self.webControl = webControl
        (events, eventSink) = AsyncStream.makeStream(of: CaptureEvent.self)
    }

    deinit {
        session?.cancel()
        eventSink.finish()
    }

    public var descriptor: DeviceDescriptor {
        var current = initialDescriptor
        current.edidSupport = .managedByEncoder(webControlURL)
        return current
    }

    /// The encoder's web page, once the connection has announced one.
    public var webControlURL: URL? { webControl.url(for: initialDescriptor.id) }

    /// `format` is ignored: the sender decides.
    public func start(format: VideoFormat, video: any FrameSink, audio: (any AudioSink)?) async throws {
        let library = try runtime.requireLibrary()
        let session = try lock.withLock { () -> NDIReceiveSession in
            guard !used else { throw CaptureError.deviceBusy }
            guard let receiver = cndi_receiver_create(library, initialDescriptor.name, receiverName) else {
                throw CaptureError.system("NDI could not create a receiver")
            }
            used = true
            let session = NDIReceiveSession(receiver: receiver, id: initialDescriptor.id, gain: gain,
                                            video: video, audio: audio, events: eventSink, webControl: webControl)
            self.session = session
            return session
        }
        session.start()
    }

    public func stop() async {
        let running = lock.withLock {
            used = true
            defer { session = nil }
            return session
        }
        await running?.stop()
        eventSink.finish()
    }
}

/// The receive thread and everything only it touches. Destroys the receiver on exit.
private final class NDIReceiveSession: @unchecked Sendable {
    /// Upper bound so a sender that outruns us cannot starve the picture.
    private static let maxSkipped = 8

    private let receiver: OpaquePointer
    private let id: DeviceID
    private let gain: Float
    private let video: any FrameSink
    private let audio: (any AudioSink)?
    private let events: AsyncStream<CaptureEvent>.Continuation
    private let webControl: NDIWebControlStore

    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private var buffers = NDIPixelBuffers()
    private var samples: [Float] = []
    private var sequence: UInt64 = 0
    private var skipped = 0
    private var reportedFailure = false

    init(receiver: OpaquePointer, id: DeviceID, gain: Float, video: any FrameSink, audio: (any AudioSink)?,
         events: AsyncStream<CaptureEvent>.Continuation, webControl: NDIWebControlStore) {
        self.receiver = receiver
        self.id = id
        self.gain = gain
        self.video = video
        self.audio = audio
        self.events = events
        self.webControl = webControl
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "ndi-receive"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func cancel() { lock.withLock { cancelled = true } }

    /// Returns once the thread has left the receiver.
    func stop() async {
        await withCheckedContinuation { continuation in
            let done = lock.withLock {
                cancelled = true
                if !finished { waiters.append(continuation) }
                return finished
            }
            if done { continuation.resume() }
        }
    }

    private func run() {
        var monitor = NDIPictureMonitor(startedAt: CACurrentMediaTime())
        var frame = cndi_frame()
        while !lock.withLock({ cancelled }) {
            autoreleasepool {
                let type = cndi_receiver_capture(receiver, &frame, 100)
                switch type {
                case CNDI_FRAME_VIDEO:
                    handleVideo(&frame, monitor: &monitor)
                case CNDI_FRAME_AUDIO:
                    deliverAudio(frame.audio)
                    cndi_receiver_free(receiver, &frame)
                case CNDI_FRAME_STATUS_CHANGE:
                    readWebControl()
                case CNDI_FRAME_ERROR:
                    // The library keeps reconnecting. Do not spin while it does.
                    Thread.sleep(forTimeInterval: 0.1)
                default:
                    break
                }
                let connected = type != CNDI_FRAME_ERROR && cndi_receiver_connections(receiver) > 0
                monitor.tick(connected: connected, at: CACurrentMediaTime()).forEach { events.yield($0) }
            }
        }
        cndi_receiver_destroy(receiver)
        let waiting = lock.withLock {
            finished = true
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume() }
    }

    private func handleVideo(_ frame: inout cndi_frame, monitor: inout NDIPictureMonitor) {
        // Newest wins: skip straight past anything that already has a successor waiting.
        if skipped < Self.maxSkipped, cndi_receiver_video_queue_depth(receiver) > 0 {
            skipped += 1
            cndi_receiver_free(receiver, &frame)
            return
        }
        skipped = 0
        let arrival = CACurrentMediaTime()
        let info = frame.video
        let buffer = buffers.makeBuffer(from: info)
        cndi_receiver_free(receiver, &frame)

        guard let buffer else {
            if !reportedFailure {
                reportedFailure = true
                let supported = info.fourcc == CNDI_FOURCC_UYVY || info.fourcc == CNDI_FOURCC_UYVA
                events.yield(.failed(supported ? .system("NDI frame could not be copied") : .formatNotSupported))
            }
            return
        }
        let format = ndiVideoFormat(info, height: CVPixelBufferGetHeight(buffer))
        let changes = monitor.video(format: format, at: arrival)
        if !changes.isEmpty { readWebControl() }
        changes.forEach { events.yield($0) }
        sequence += 1
        video.receive(CapturedFrame(pixelBuffer: buffer, arrivalTime: arrival, sourceTime: nil, sequence: sequence))
    }

    private func deliverAudio(_ frame: cndi_audio) {
        guard let audio, frame.fourcc == CNDI_FOURCC_FLTP, let data = frame.data,
              frame.samples > 0, frame.channels > 0, frame.sample_rate > 0 else { return }
        // Channels past 8 have no place in the WAVE layout and are dropped.
        let channels = min(Int(frame.channels), 8), frames = Int(frame.samples)
        if samples.count < frames * channels { samples = [Float](repeating: 0, count: frames * channels) }
        samples.withUnsafeMutableBufferPointer { output in
            guard let base = output.baseAddress else { return }
            interleave(planar: data, channelStride: Int(frame.channel_stride), frames: frames, channels: channels,
                       gain: gain, into: base)
            audio.receive(samples: base, frames: frames, channels: channels, sampleRate: Double(frame.sample_rate))
        }
    }

    private func readWebControl() {
        guard let string = cndi_receiver_web_control(receiver) else {
            webControl.set(nil, for: id)
            return
        }
        webControl.set(URL(string: String(cString: string)), for: id)
        cndi_receiver_free_string(receiver, string)
    }
}

/// `height` is the delivered height. Single fields arrive at twice the frame rate.
func ndiVideoFormat(_ video: cndi_video, height: Int) -> VideoFormat {
    let isField = video.scan == Int32(CNDI_SCAN_FIELD_0.rawValue) || video.scan == Int32(CNDI_SCAN_FIELD_1.rawValue)
    let rate = video.rate_denominator > 0 ? Double(video.rate_numerator) / Double(video.rate_denominator) : 0
    return VideoFormat(width: Int(video.width), height: height, frameRate: isField ? rate * 2 : rate,
                       pixelFormat: kCVPixelFormatType_422YpCbCr8, codec: .ndi)
}
