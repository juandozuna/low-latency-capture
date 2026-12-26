import CoreAudio
import Darwin
import LLCCore
import Testing
@testable import AudioPipeline

private nonisolated(unsafe) var simulatedTicks: UInt64 = 0

/// Two clocks 150 ppm apart make the block phases slide past each other. The correction must follow the
/// clocks, not the phase: swings are heard as wobbling pitch.
@Suite(.serialized) struct ClockSteadinessTests {
    /// Minutes long in a debug build. Run with: swift test -c release -Xswiftc -enable-testing
    @Test(.enabled(if: soakEnabled), arguments: [150.0, -150.0])
    func correctionStaysNearTheRealClockDifference(ppm: Double) throws {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticksPerSecond = 1e9 * Double(info.denom) / Double(info.numer)
        let block = 512
        let core = try AudioCore()
        let renderer = Renderer(core: core, outputRate: 48000, hostTime: { simulatedTicks })
        let samples = [Float](repeating: 0.1, count: block * ChannelMap.slots)
        let output = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
        defer { output.deallocate() }
        var state = ProducerState(source: .pcm, channels: 2, sampleRate: 48000, chunk: block, hasSignal: true)

        let step = Double(block) / 48000
        let inputStep = step / (1 + ppm / 1e6)
        var nextInput = inputStep
        var worst = 0.0
        let renders = Int(200 / step)
        for i in 1...renders {
            let now = Double(i) * step + 1
            while nextInput + 1 <= now {
                _ = llc_ring_write(core.pcmRing, samples, UInt32(block))
                state.writtenAt = UInt64((nextInput + 1) * ticksPerSecond)
                let latest = state
                core.producer.access { $0 = latest }
                nextInput += inputStep
            }
            simulatedTicks = UInt64(now * ticksPerSecond)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(block * 2 * MemoryLayout<Float>.stride), mData: output))
            renderer.render(UnsafeMutableAudioBufferListPointer(&list))
            if Double(i) * step > 60 { core.rendered.access { worst = max(worst, abs($0.driftPPM - ppm)) } }
        }
        var underruns = 0
        core.rendered.access { underruns = $0.underruns }
        #expect(underruns == 0)
        #expect(worst < 60, "worst deviation \(worst) ppm")
    }
}
