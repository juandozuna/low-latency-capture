import CaptureContracts
import Foundation
import Testing
@testable import WorkshopUI

struct StatsTextTests {
    private func sample(_ time: TimeInterval, audioRunning: Bool = true) -> StatsSample {
        var audio = AudioStatus()
        audio.isRunning = audioRunning
        return StatsSample(time: Date(timeIntervalSince1970: time), video: VideoStatus(), audio: audio)
    }

    @Test func missingValuesAreNotZero() {
        #expect(StatsText.metrics(nil).allSatisfy { $0.value == StatsText.missing && $0.spoken == "no data" })
        let silent = StatsText.metrics(sample(0, audioRunning: false))
        #expect(silent.first { $0.label == "Audio delay" }?.value == StatsText.missing)
        #expect(silent.first { $0.label == "Dropped" }?.value == "0")
    }

    @Test func historyKeepsSixtySeconds() {
        let points = StatsText.history([sample(0), sample(50), sample(100, audioRunning: false)])
        #expect(points.map(\.secondsAgo) == [-50, 0])
        #expect(points.last?.drift == nil)
        #expect(StatsText.history([]).isEmpty)
    }

    @Test func picksADisplayOtherThanTheCurrentOne() {
        let displays = [DisplayInfo(id: 1, name: "A", refreshRate: 60), DisplayInfo(id: 2, name: "B", refreshRate: 60)]
        #expect(StatsText.testDisplay(chosen: nil, displays: displays, current: 1) == 2)
        #expect(StatsText.testDisplay(chosen: 1, displays: displays, current: 1) == 1)
        #expect(StatsText.testDisplay(chosen: 9, displays: displays, current: 2) == 1)
        #expect(StatsText.testDisplay(chosen: nil, displays: [], current: nil) == nil)
    }
}
