import CaptureContracts
@testable import CaptureSessionKit
import Foundation
import Testing

private func temporarySettings() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json")
}

@MainActor private struct App {
    let state = StudioState()
    let catalog = FakeCatalog()
    let log = Log()
    let coordinator: CaptureCoordinator

    init(url: URL) {
        coordinator = CaptureCoordinator(state: state, catalog: catalog, factories: [FakeFactory(log: log)],
                                         presenter: FakePresenter(), audio: FakeAudio(log: log),
                                         store: ProfileStore(url: url), system: FakeSystem(), latencyProbe: nil)
        coordinator.launch()
    }

    func play(_ cards: [DeviceDescriptor]) async -> Bool {
        catalog.send(cards)
        for _ in 0..<400 where state.phase != .playing { try? await Task.sleep(for: .milliseconds(5)) }
        return state.phase == .playing
    }
}

private let cards = [card("a"), card("x", product: 1)]

@MainActor struct ProfileStoreTests {
    @Test func settingsSurviveANewStore() throws {
        let url = temporarySettings()
        var record = DeviceRecord()
        record.video.brightness = 0.25
        record.video.format = card("a").formats[1]
        record.audio.volume = 0.4
        record.audio.bufferFrames = 256
        record.audio.outputUID = "speakers"
        record.profiles = [DeviceProfile(name: "Couch", video: record.video, audio: record.audio)]
        record.activeProfileID = record.profiles[0].id
        let first = ProfileStore(url: url)
        try first.save(DeviceRecord(), for: "other")
        try first.save(record, for: "card")

        let second = ProfileStore(url: url)
        try second.load()
        #expect(second.lastDevice == "card")
        #expect(second.record(for: "card") == record)
        #expect(second.record(for: "other") == DeviceRecord())
    }

    @Test func aNewCoordinatorReopensTheLastCardWithItsSettings() async {
        let url = temporarySettings()
        let first = App(url: url)
        #expect(await first.play(cards))
        first.coordinator.select(DeviceID(rawValue: "x"))
        var audio = first.state.audio
        audio.volume = 0.4
        first.coordinator.setAudio(audio)
        var video = first.state.video
        video.format = cards[1].formats[1]
        video.contrast = 0.3
        first.coordinator.setVideo(video)
        first.coordinator.saveProfile(named: "Night")
        await first.coordinator.shutDown()

        let second = App(url: url)
        #expect(await second.play(cards))
        #expect(second.state.selectedDeviceID?.rawValue == "x")
        #expect(second.state.audio.volume == 0.4)
        #expect(second.state.video.contrast == 0.3)
        #expect(second.state.video.format?.height == 720)
        #expect(second.state.profiles.map(\.name) == ["Night"])
        #expect(second.state.activeProfileID == second.state.profiles.first?.id)
        #expect(second.log.all.contains("start x 720p60"))
        await second.coordinator.shutDown()
    }

    @Test func profilesSaveSelectDeleteAndReset() async {
        let url = temporarySettings()
        let app = App(url: url)
        #expect(await app.play(cards))
        var audio = app.state.audio
        audio.volume = 0.2
        app.coordinator.setAudio(audio)
        var video = app.state.video
        video.saturation = -0.5
        video.format = cards[0].formats[1]
        app.coordinator.setVideo(video)

        app.coordinator.saveProfile(named: "   ")
        #expect(app.state.profiles.isEmpty)
        app.coordinator.saveProfile(named: "  Quiet ")
        let id = app.state.profiles.first?.id
        #expect(app.state.profiles.map(\.name) == ["Quiet"])
        #expect(app.state.activeProfileID == id)

        app.coordinator.resetToDefaults()
        #expect(app.state.activeProfileID == nil)
        #expect(app.state.audio == AudioSettings())
        #expect(app.state.video.saturation == 0)
        #expect(app.state.video.format?.height == 1080)

        app.coordinator.selectProfile(id!)
        #expect(app.state.activeProfileID == id)
        #expect(app.state.audio.volume == 0.2)
        #expect(app.state.video.saturation == -0.5)
        #expect(app.state.video.format?.height == 720)

        app.coordinator.deleteProfile(id!)
        #expect(app.state.profiles.isEmpty)
        #expect(app.state.activeProfileID == nil)
        await app.coordinator.shutDown()

        let stored = ProfileStore(url: url)
        #expect(throws: Never.self) { try stored.load() }
        #expect(stored.record(for: cards[0].settingsKey).profiles.isEmpty)
    }
}
