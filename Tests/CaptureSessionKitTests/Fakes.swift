import AppKit
import CaptureContracts
@testable import CaptureSessionKit
import os

final class FakeCatalog: DeviceCatalog, @unchecked Sendable {
    private let pair = AsyncStream.makeStream(of: [DeviceDescriptor].self)
    func devices() -> AsyncStream<[DeviceDescriptor]> { pair.stream }
    func rescan() async {}
    func send(_ devices: [DeviceDescriptor]) { pair.continuation.yield(devices) }
}

final class FakeSource: CaptureSource, @unchecked Sendable {
    let descriptor: DeviceDescriptor
    let events: AsyncStream<CaptureEvent>
    let continuation: AsyncStream<CaptureEvent>.Continuation
    let log: Log
    init(_ descriptor: DeviceDescriptor, log: Log) {
        self.descriptor = descriptor; self.log = log
        (events, continuation) = AsyncStream.makeStream(of: CaptureEvent.self)
    }
    func start(format: VideoFormat, video: any FrameSink, audio: (any AudioSink)?) async throws {
        log.add("start \(descriptor.id.rawValue) \(format.shortName)")
        if let error = log.startError { throw error }
        continuation.yield(.started(format))
    }
    func stop() async { log.add("stop \(descriptor.id.rawValue)") }
}

final class Log: @unchecked Sendable {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    var startError: CaptureError?
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

final class FakeFactory: CaptureSourceFactory, @unchecked Sendable {
    let kind = DeviceKind.usb
    let log: Log
    var last: FakeSource?
    init(log: Log) { self.log = log }
    func makeSource(for device: DeviceDescriptor) throws -> any CaptureSource {
        let source = FakeSource(device, log: log)
        last = source
        return source
    }
}

final class NullAudioSink: AudioSink {
    func receive(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double) {}
}

final class NullSink: FrameSink { func receive(_ frame: CapturedFrame) {} }

@MainActor final class FakePresenter: VideoPresenter {
    let view = NSView()
    nonisolated let sink: any FrameSink = NullSink()
    var isFrozen = false
    func apply(_ settings: VideoSettings) {}
    func setFrozen(_ frozen: Bool) { isFrozen = frozen }
    func clear() {}
    nonisolated func status() -> VideoStatus { VideoStatus() }
}

final class FakeAudio: AudioEngine, @unchecked Sendable {
    let log: Log
    var startError: AudioEngineError?
    init(log: Log) { self.log = log }
    func devices() -> AsyncStream<[AudioDevice]> { AsyncStream { $0.finish() } }
    func start(settings: AudioSettings, fallbackInputUID: String?) async throws {
        log.add("audio \(settings.inputUID ?? fallbackInputUID ?? "none")")
        if let startError { throw startError }
    }
    func startExternal(settings: AudioSettings) async throws -> any AudioSink { throw AudioEngineError.formatNotSupported }
    var externalSink: any AudioSink { NullAudioSink() }
    func update(settings: AudioSettings) async throws { log.add("audio update") }
    func stop() async {}
    func errors() -> AsyncStream<AudioEngineError> { AsyncStream { $0.finish() } }
    func status() -> AudioStatus { AudioStatus() }
}

@MainActor final class FakeSystem: SystemServices {
    var camera = PermissionState.granted
    var microphone = PermissionState.granted
    var latency: Result<LatencyResult, any Error> = .failure(LatencyTestError.flashNotSeen)
    func permission(_ kind: SystemPermission) -> PermissionState { kind == .camera ? camera : microphone }
    func requestPermission(_ kind: SystemPermission) async -> PermissionState { permission(kind) }
    func openSettings(for kind: SystemPermission) {}
    func toggleFullScreen() {}
    func openEncoderPage(for device: DeviceDescriptor) {}
    func runLatencyTest(on displayID: UInt32, samples: Int) async throws -> LatencyResult { try latency.get() }
}

func card(_ id: String, product: UInt16 = 0x7588, audio: String? = "card-audio") -> DeviceDescriptor {
    DeviceDescriptor(id: DeviceID(rawValue: id), kind: .usb, name: "Card",
                     usb: USBIdentity(vendorID: 0xeba4, productID: product, locationID: 1),
                     formats: [1080, 720].map { VideoFormat(width: $0 * 16 / 9, height: $0, frameRate: 60, pixelFormat: 0, codec: .mjpeg) },
                     audioDeviceUID: audio, audioInputChannels: 2, edidSupport: .readOnly(reason: "test"))
}
