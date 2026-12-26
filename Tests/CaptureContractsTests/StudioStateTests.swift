import Testing
@testable import CaptureContracts

@MainActor struct StudioStateTests {
    private func state(fps: Double, hz: Double, mode: DisplayMode) -> StudioState {
        let s = StudioState()
        s.video.displayMode = mode
        s.video.format = VideoFormat(width: 1920, height: 1080, frameRate: fps, pixelFormat: 0, codec: .mjpeg)
        s.displays = [DisplayInfo(id: 1, name: "Test", refreshRate: hz)]
        s.currentDisplayID = 1
        return s
    }
    @Test func warnsFor60On75() { #expect(state(fps: 60, hz: 75, mode: .smooth).willJudder) }
    @Test func acceptsMultiples() { #expect(!state(fps: 60, hz: 120, mode: .smooth).willJudder) }
    @Test func ignoresLowestLatency() { #expect(!state(fps: 60, hz: 75, mode: .lowestLatency).willJudder) }
    @Test func acceptsNTSCRates() { #expect(!state(fps: 59.94, hz: 60, mode: .smooth).willJudder) }
}
