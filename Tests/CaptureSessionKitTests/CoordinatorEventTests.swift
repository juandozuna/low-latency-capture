import CaptureContracts
@testable import CaptureSessionKit
import Foundation
import os
import Testing

private final class TrackedSource: CaptureSource, @unchecked Sendable {
    let descriptor: DeviceDescriptor
    let events: AsyncStream<CaptureEvent>
    let continuation: AsyncStream<CaptureEvent>.Continuation
    private let flags = OSAllocatedUnfairLock(initialState: (started: false, stopped: false))
    var isStarted: Bool { flags.withLock { $0.started } }
    var isStopped: Bool { flags.withLock { $0.stopped } }

    init(_ descriptor: DeviceDescriptor) {
        self.descriptor = descriptor
        (events, continuation) = AsyncStream.makeStream(of: CaptureEvent.self)
    }

    func start(format: VideoFormat, video: any FrameSink, audio: (any AudioSink)?) async throws {
        flags.withLock { $0.started = true }
        try await Task.sleep(for: .milliseconds(20)) // opening a device takes a while
        continuation.yield(.started(format))
    }

    func stop() async { flags.withLock { $0.stopped = true } }
}

private final class TrackedFactory: CaptureSourceFactory, @unchecked Sendable {
    let kind = DeviceKind.usb
    private let made = OSAllocatedUnfairLock(initialState: [TrackedSource]())
    var sources: [TrackedSource] { made.withLock { $0 } }
    var live: [TrackedSource] { sources.filter { !$0.isStopped } }
    func makeSource(for device: DeviceDescriptor) throws -> any CaptureSource {
        let source = TrackedSource(device)
        made.withLock { $0.append(source) }
        return source
    }
}

@MainActor private struct Rig {
    let state = StudioState()
    let catalog = FakeCatalog()
    let log = Log()
    let presenter = FakePresenter()
    let factory = TrackedFactory()
    let audio: FakeAudio
    let coordinator: CaptureCoordinator

    init() {
        audio = FakeAudio(log: log)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("settings.json")
        coordinator = CaptureCoordinator(state: state, catalog: catalog, factories: [factory], presenter: presenter,
                                         audio: audio, store: ProfileStore(url: url), system: FakeSystem(), latencyProbe: nil)
    }

    func until(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    func playing(_ cards: [DeviceDescriptor] = [card("a")]) async -> Bool {
        coordinator.launch()
        catalog.send(cards)
        let ok = await until { state.phase == .playing }
        await coordinator.settle()
        return ok
    }
}

@MainActor struct CoordinatorEventTests {
    @Test func disconnectedShowsUnpluggedAndTheSamePortReconnects() async {
        let rig = Rig()
        #expect(await rig.playing())
        rig.factory.sources[0].continuation.yield(.disconnected)
        #expect(await rig.until { rig.state.phase == .unplugged(deviceName: "Card") && rig.factory.live.isEmpty })
        #expect(rig.presenter.isFrozen)

        rig.catalog.send([card("a")])
        #expect(await rig.until { rig.state.phase == .playing })
        #expect(rig.factory.sources.count == 2)
        #expect(rig.factory.live.map(\.descriptor.id.rawValue) == ["a"])
        #expect(!rig.presenter.isFrozen)
        await rig.coordinator.shutDown()
    }

    @Test func failureShowsItsWordsAndStopsTheEngine() async {
        let rig = Rig()
        #expect(await rig.playing())
        rig.factory.sources[0].continuation.yield(.failed(.system("the cable fell out")))
        #expect(await rig.until {
            guard case .failed(let message) = rig.state.phase else { return false }
            return message.contains("the cable fell out") && rig.factory.live.isEmpty
        })
        await rig.coordinator.settle()
        #expect(rig.factory.sources.count == 1) // no restart behind the user's back
        await rig.coordinator.shutDown()
    }

    @Test func aFormatTakenByAnotherAppCanBeReclaimed() async {
        let rig = Rig()
        #expect(await rig.playing())
        let theirs = card("a").formats[1]
        rig.factory.sources[0].continuation.yield(.formatChangedByOtherApp(theirs))
        #expect(await rig.until { rig.state.phase == .inUseElsewhere(current: theirs) })
        #expect(rig.state.video.format?.height == 1080) // ours is still the wanted one

        rig.coordinator.reclaimFormat()
        #expect(await rig.until { rig.state.phase == .playing })
        #expect(rig.factory.sources.count == 2)
        #expect(rig.factory.sources[0].isStopped)
        #expect(rig.factory.live.count == 1)
        #expect(rig.state.video.format?.height == 1080)
        await rig.coordinator.shutDown()
    }

    @Test(arguments: [false, true])
    func rapidSelectionEndsOnTheLastCardWithOneSource(midStart: Bool) async {
        let rig = Rig()
        let cards = [card("a"), card("b", product: 1)]
        #expect(await rig.playing(cards))
        rig.coordinator.select(DeviceID(rawValue: "b"))
        if midStart {
            #expect(await rig.until { rig.factory.sources.last?.descriptor.id.rawValue == "b" && rig.factory.sources.last!.isStarted })
        }
        rig.coordinator.select(DeviceID(rawValue: "a"))
        await rig.coordinator.settle()
        #expect(await rig.until { rig.state.phase == .playing })
        #expect(rig.state.selectedDeviceID?.rawValue == "a")
        #expect(rig.factory.live.map(\.descriptor.id.rawValue) == ["a"])
        await rig.coordinator.shutDown()
        #expect(rig.factory.live.isEmpty)
    }

    @Test func everyCaptureErrorNamesACauseOrNextStep() {
        #expect(CaptureCoordinator.phase(for: CaptureError.permissionDenied) == .cameraPermission(.denied))
        let expected: [(CaptureError, String)] = [
            (.deviceNotFound, "Plug it back in"),
            (.deviceBusy, "Another app is using this device. Close it there"),
            (.formatNotSupported, "Choose another resolution or frame rate"),
            (.runtimeMissing("NDI Runtime"), "NDI Runtime is not installed"),
            (.system("error -12"), "error -12"),
        ]
        for (error, words) in expected {
            guard case .failed(let message) = CaptureCoordinator.phase(for: error) else {
                Issue.record("\(error)"); continue
            }
            #expect(message.contains(words), "\(message)")
        }
    }

    @Test func everyAudioErrorNamesACauseOrNextStep() {
        let expected: [(AudioEngineError, [String])] = [
            (.permissionDenied, ["System Settings"]),
            (.deviceNotFound("uid"), ["Choose another one in the Audio tab"]),
            (.formatNotSupported, ["format this app can't play"]),
            (.system(operation: "start audio device", status: -50), ["start audio device", "-50"]),
        ]
        for (error, words) in expected {
            let message = CaptureCoordinator.message(forAudio: error)
            for word in words { #expect(message.contains(word), "\(message)") }
        }
    }
}
