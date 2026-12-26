import CaptureContracts
import CoreVideo
import Testing
@testable import VideoPipeline

@Test func mailboxKeepsOnlyTheNewestFrame() {
    let mailbox = FrameMailbox()
    let buffer = makeBuffer(kCVPixelFormatType_32BGRA)
    #expect(mailbox.put(frame(buffer, sequence: 1)) == false)
    #expect(mailbox.put(frame(buffer, sequence: 2)) == true)
    #expect(mailbox.take()?.sequence == 2)
    #expect(mailbox.take() == nil)
    #expect(mailbox.put(frame(buffer, sequence: 3)) == false)
}

@Test func statisticsCoverTheLastSecond() {
    let stats = VideoStats()
    for i in 0..<120 {
        let time = Double(i) / 60
        stats.arrived(at: time)
        stats.presented(at: time, arrival: i % 2 == 0 ? time - 0.01 : nil)
    }
    stats.dropped()
    stats.repeated()
    stats.repeated()
    let status = stats.status(at: 2)
    #expect(abs(status.captureFPS - 60) < 0.5)
    #expect(abs(status.presentFPS - 60) < 0.5)
    #expect(abs(status.frameAgeMilliseconds - 10) < 0.001)
    #expect(status.dropped == 1)
    #expect(status.repeated == 2)

    let stale = stats.status(at: 10)
    #expect(stale.captureFPS == 0)
    #expect(stale.frameAgeMilliseconds == 0)
    #expect(stale.dropped == 1)
}

@Test func latencyStatistics() {
    let odd = LatencyResult(samples: [30, 10, 20])
    #expect(odd.medianMilliseconds == 20)
    #expect(odd.minimumMilliseconds == 10)
    #expect(odd.maximumMilliseconds == 30)
    #expect(odd.samples == 3)
    #expect(LatencyResult(samples: [40, 10, 30, 20]).medianMilliseconds == 25)
}
