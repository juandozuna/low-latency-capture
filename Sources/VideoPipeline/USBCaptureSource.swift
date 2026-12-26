import AVFoundation
import CaptureContracts
import QuartzCore

public struct USBCaptureSourceFactory: CaptureSourceFactory {
    public var kind: DeviceKind { .usb }
    public init() {}
    public func makeSource(for device: DeviceDescriptor) throws -> any CaptureSource {
        guard device.kind == .usb else { throw CaptureError.deviceNotFound }
        return USBCaptureSource(descriptor: device)
    }
}

final class USBCaptureSource: CaptureSource, @unchecked Sendable {
    let descriptor: DeviceDescriptor
    let events: AsyncStream<CaptureEvent>
    private let eventSink: AsyncStream<CaptureEvent>.Continuation
    private let control = DispatchQueue(label: "capture.usb.control", qos: .userInitiated)
    private let samples = DispatchQueue(label: "capture.usb.samples", qos: .userInteractive)

    // Owned by `control`.
    private var session: AVCaptureSession?
    private var output: AVCaptureVideoDataOutput?
    private var tap: FrameTap?
    private var observers: [any NSObjectProtocol] = []
    private var formatObservation: NSKeyValueObservation?
    private var expectedFormat: AVCaptureDevice.Format?

    init(descriptor: DeviceDescriptor) {
        self.descriptor = descriptor
        (events, eventSink) = AsyncStream.makeStream(of: CaptureEvent.self)
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        eventSink.finish()
    }

    /// Audio is ignored: USB cards expose it as a separate Core Audio device.
    func start(format: VideoFormat, video: any FrameSink, audio: (any AudioSink)?) async throws {
        // Never prompt from here; the app asks for access.
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { throw CaptureError.permissionDenied }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            control.async {
                self.tearDown()
                do {
                    try self.open(format: format, sink: video)
                    done.resume()
                } catch {
                    self.tearDown()
                    done.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { done in
            control.async {
                self.tearDown()
                done.resume()
            }
        }
    }

    private func open(format: VideoFormat, sink: any FrameSink) throws {
        guard let device = findDevice() else { throw CaptureError.deviceNotFound }
        let (deviceFormat, duration) = try Self.match(format, on: device)

        let session = AVCaptureSession()
        self.session = session
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch { throw Self.map(error) }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true

        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CaptureError.system("The capture session rejected the device.")
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()

        // Asking for the device's own pixel format means no conversion.
        guard output.availableVideoPixelFormatTypes.contains(format.pixelFormat) else { throw CaptureError.formatNotSupported }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format.pixelFormat]

        let tap = FrameTap(sink: sink, events: eventSink, clock: session.synchronizationClock)
        self.tap = tap
        self.output = output
        output.setSampleBufferDelegate(tap, queue: samples)
        observe(session: session, device: device)

        // macOS has no input-priority preset: the session may replace activeFormat when it starts,
        // so the configuration lock is held until it is running.
        do { try device.lockForConfiguration() } catch { throw Self.map(error) }
        defer { device.unlockForConfiguration() }
        device.activeFormat = deviceFormat
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        session.startRunning()
        guard session.isRunning else {
            throw device.isInUseByAnotherApplication ? CaptureError.deviceBusy : CaptureError.system("The capture session did not start.")
        }

        expectedFormat = device.activeFormat
        formatObservation = device.observe(\.activeFormat) { [weak self] device, _ in
            guard let self else { return }
            self.control.async { self.formatChanged(on: device, session: session) }
        }
        var actual = Self.videoFormat(of: device, codec: format.codec)
        if actual.frameRate <= 0 { actual.frameRate = format.frameRate }
        eventSink.yield(.started(actual))
        samples.async { tap.startWatchdog(on: self.samples) }
    }

    private func tearDown() {
        formatObservation?.invalidate()
        formatObservation = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        output?.setSampleBufferDelegate(nil, queue: nil)
        if let tap { samples.sync { tap.stop() } }
        session?.stopRunning()
        session = nil
        output = nil
        tap = nil
        expectedFormat = nil
    }

    private func observe(session: AVCaptureSession, device: AVCaptureDevice) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.control.async { self.end(session, with: .disconnected) }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self.control.async {
                switch (error?.domain, error?.code) {
                case (AVFoundationErrorDomain, AVError.Code.deviceWasDisconnected.rawValue),
                     (AVFoundationErrorDomain, AVError.Code.deviceNotConnected.rawValue):
                    self.end(session, with: .disconnected)
                default:
                    self.end(session, with: .failed(error.map(Self.map) ?? .system("Capture session error.")))
                }
            }
        })
    }

    private func end(_ ended: AVCaptureSession, with event: CaptureEvent) {
        guard session === ended else { return }
        tearDown()
        eventSink.yield(event)
    }

    private func formatChanged(on device: AVCaptureDevice, session changed: AVCaptureSession) {
        guard session === changed, device.activeFormat != expectedFormat else { return }
        expectedFormat = device.activeFormat
        eventSink.yield(.formatChangedByOtherApp(Self.videoFormat(of: device, codec: descriptor.formats.first?.codec ?? .unknown)))
    }

    private func findDevice() -> AVCaptureDevice? {
        if let device = AVCaptureDevice(uniqueID: descriptor.id.rawValue) { return device }
        guard let usb = descriptor.usb else { return nil }
        let value = UInt64(usb.locationID) << 32 | UInt64(usb.vendorID) << 16 | UInt64(usb.productID)
        return AVCaptureDevice(uniqueID: String(format: "0x%llx", value))
    }

    /// The device format and a frame duration it accepts. Unsupported durations raise an Objective-C exception.
    private static func match(_ wanted: VideoFormat, on device: AVCaptureDevice) throws -> (AVCaptureDevice.Format, CMTime) {
        for format in device.formats {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard Int(size.width) == wanted.width, Int(size.height) == wanted.height,
                  CMFormatDescriptionGetMediaSubType(format.formatDescription) == wanted.pixelFormat else { continue }
            let ranges = format.videoSupportedFrameRateRanges
            // Prefer the range's own exact duration (for example 1000000/60000240).
            if let range = ranges.first(where: { abs($0.maxFrameRate - wanted.frameRate) < 0.01 }) {
                return (format, range.minFrameDuration)
            }
            let duration = CMTime(value: 1000, timescale: CMTimeScale((wanted.frameRate * 1000).rounded()))
            if ranges.contains(where: { CMTimeCompare(duration, $0.minFrameDuration) >= 0 && CMTimeCompare(duration, $0.maxFrameDuration) <= 0 }) {
                return (format, duration)
            }
        }
        throw CaptureError.formatNotSupported
    }

    private static func videoFormat(of device: AVCaptureDevice, codec: WireCodec) -> VideoFormat {
        let description = device.activeFormat.formatDescription
        let size = CMVideoFormatDescriptionGetDimensions(description)
        let seconds = CMTimeGetSeconds(device.activeVideoMinFrameDuration)
        return VideoFormat(width: Int(size.width), height: Int(size.height), frameRate: seconds > 0 ? 1 / seconds : 0,
                           pixelFormat: CMFormatDescriptionGetMediaSubType(description), codec: codec)
    }

    private static func map(_ error: any Error) -> CaptureError {
        let error = error as NSError
        guard error.domain == AVFoundationErrorDomain else { return .system(error.localizedDescription) }
        switch error.code {
        case AVError.Code.deviceInUseByAnotherApplication.rawValue,
             AVError.Code.deviceAlreadyUsedByAnotherSession.rawValue,
             AVError.Code.deviceLockedForConfigurationByAnotherProcess.rawValue: return .deviceBusy
        case AVError.Code.applicationIsNotAuthorizedToUseDevice.rawValue: return .permissionDenied
        default: return .system(error.localizedDescription)
        }
    }
}

/// All state is confined to the sample queue.
private final class FrameTap: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private static let timeout = 2.0
    private let sink: any FrameSink
    private let events: AsyncStream<CaptureEvent>.Continuation
    private let clock: CMClock?
    private var sequence: UInt64 = 0
    private var lastFrame = CACurrentMediaTime()
    private var silent = false
    private var stopped = false
    private var watchdog: (any DispatchSourceTimer)?

    init(sink: any FrameSink, events: AsyncStream<CaptureEvent>.Continuation, clock: CMClock?) {
        self.sink = sink
        self.events = events
        self.clock = clock
    }

    func startWatchdog(on queue: DispatchQueue) {
        guard !stopped else { return }
        lastFrame = max(lastFrame, CACurrentMediaTime())
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self, !self.silent, CACurrentMediaTime() - self.lastFrame >= Self.timeout else { return }
            self.silent = true
            self.events.yield(.noPicture)
        }
        timer.resume()
        watchdog = timer
    }

    func stop() {
        stopped = true
        watchdog?.cancel()
        watchdog = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let arrival = CACurrentMediaTime()
        guard !stopped, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = arrival
        if silent {
            silent = false
            events.yield(.pictureRestored)
        }
        var sourceTime: Double?
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let clock, timestamp.isValid {
            let host = CMSyncConvertTime(timestamp, from: clock, to: CMClockGetHostTimeClock())
            if host.isValid { sourceTime = CMTimeGetSeconds(host) }
        }
        sequence += 1
        sink.receive(CapturedFrame(pixelBuffer: pixelBuffer, arrivalTime: arrival, sourceTime: sourceTime, sequence: sequence))
    }
}
