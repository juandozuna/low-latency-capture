import CaptureContracts
@testable import CaptureSessionKit
import Foundation
import Testing

@MainActor private final class Rig {
    let state = StudioState()
    let catalog = FakeCatalog()
    let log = Log()
    let presenter = FakePresenter()
    let system = FakeSystem()
    let factory: FakeFactory
    let audio: FakeAudio
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json")
    let coordinator: CaptureCoordinator

    init() {
        factory = FakeFactory(log: log)
        audio = FakeAudio(log: log)
        coordinator = CaptureCoordinator(state: state, catalog: catalog, factories: [factory], presenter: presenter,
                                         audio: audio, store: ProfileStore(url: url), system: system, latencyProbe: nil)
    }

    func until(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

@MainActor struct CaptureCoordinatorTests {
    @Test func playsTheFirstCardWithItsOwnSound() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        #expect(await rig.until { rig.state.phase == .playing && rig.log.all.contains("audio card-audio") })
        #expect(rig.state.video.format?.height == 1080)
        #expect(rig.log.all.contains("start a 1080p60"))
    }

    @Test func freezesOnUnplugAndReconnectsOnAnotherPort() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        _ = await rig.until { rig.state.phase == .playing }
        rig.catalog.send([])
        #expect(await rig.until { rig.state.phase == .unplugged(deviceName: "Card") })
        #expect(rig.presenter.isFrozen)
        rig.catalog.send([card("b")])
        #expect(await rig.until { rig.state.phase == .playing })
        #expect(rig.state.selectedDeviceID?.rawValue == "b")
        #expect(!rig.presenter.isFrozen)
    }

    @Test func doesNotGuessBetweenTwoIdenticalCards() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        _ = await rig.until { rig.state.phase == .playing }
        rig.catalog.send([card("b"), card("c")])
        #expect(await rig.until { rig.state.phase == .unplugged(deviceName: "Card") })
    }

    @Test func asksForCameraBeforeOpeningAnything() async {
        let rig = Rig()
        rig.system.camera = .notDetermined
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        #expect(await rig.until { rig.state.phase == .cameraPermission(.notDetermined) })
        #expect(rig.log.all.isEmpty)
    }

    @Test func pictureSurvivesASoundProblem() async {
        let rig = Rig()
        rig.audio.startError = .deviceNotFound("x")
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        #expect(await rig.until { rig.state.audioError != nil })
        #expect(rig.state.phase == .playing)
    }

    @Test func reportsABusyDevice() async {
        let rig = Rig()
        rig.log.startError = .deviceBusy
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        #expect(await rig.until { if case .failed = rig.state.phase { true } else { false } })
    }

    @Test func changingOnlyThePictureDoesNotRestartCapture() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        _ = await rig.until { rig.state.phase == .playing }
        var video = rig.state.video
        video.brightness = 0.2
        rig.coordinator.setVideo(video)
        await rig.coordinator.settle()
        #expect(rig.log.all.filter { $0.hasPrefix("start") }.count == 1)
    }

    @Test func remembersSettingsPerCard() async throws {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a"), card("x", product: 1)])
        _ = await rig.until { rig.state.phase == .playing }
        var audio = rig.state.audio
        audio.volume = 0.3
        rig.coordinator.setAudio(audio)
        rig.coordinator.select(DeviceID(rawValue: "x"))
        #expect(rig.state.audio.volume == 1)
        rig.coordinator.select(DeviceID(rawValue: "a"))
        #expect(rig.state.audio.volume == 0.3)
    }

    @Test func keepsADamagedSettingsFile() throws {
        let rig = Rig()
        let folder = rig.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: rig.url)
        rig.coordinator.launch()
        #expect(rig.state.notice != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("damaged") })
    }

    @Test func explainsAFlashThatNeverComesBack() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        _ = await rig.until { rig.state.phase == .playing }
        rig.coordinator.runLatencyTest(on: 1)
        #expect(await rig.until { if case .failed = rig.state.latencyTest { true } else { false } })
    }

    @Test func opensNetworkSourcesThatListNoFormats() {
        let ndi = DeviceDescriptor(id: DeviceID(rawValue: "n"), kind: .ndi, name: "N", edidSupport: .managedByEncoder(nil))
        #expect(CaptureCoordinator.format(nil, for: ndi)?.codec == .ndi)
    }

    @Test func matchesACardThatReportsAnInexactRate() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a")])
        _ = await rig.until { rig.state.phase == .playing }
        var inexact = card("a").formats[1]
        inexact.frameRate = 60.00024
        rig.factory.last?.continuation.yield(.started(inexact))
        #expect(await rig.until { rig.state.video.format == card("a").formats[1] })
    }

    @Test func startsSoundThatAppearsAfterThePicture() async {
        let rig = Rig()
        rig.coordinator.launch()
        rig.catalog.send([card("a", audio: nil)])
        #expect(await rig.until { rig.state.audioError != nil })
        rig.catalog.send([card("a")])
        #expect(await rig.until { rig.log.all.contains("audio card-audio") && rig.state.audioError == nil })
    }
}
