import CaptureContracts
import CoreAudio
import Foundation
import LLCCore
import Testing
@testable import AudioPipeline

private let block = 512

/// A Renderer over fabricated buffers, fed by writing straight into the rings.
private final class Harness {
    let core: AudioCore
    let renderer: Renderer
    let outputs: Int
    private let data: UnsafeMutablePointer<Float>
    private var written = 0
    /// Last frame of the previous render, first output channel.
    private var previous: Float = 0
    private(set) var largestStep: Float = 0

    init(outputs: Int = 2, outputRate: Double = 48000, settings: AudioSettings = AudioSettings()) throws {
        core = try AudioCore()
        renderer = Renderer(core: core, outputRate: outputRate)
        self.outputs = outputs
        data = .allocate(capacity: block * outputs)
        core.apply(settings, outputChannels: outputs, labels: [], stereoPair: (0, 1))
    }

    deinit { data.deallocate() }

    var rendered: RenderState { core.rendered.access { $0 } }

    func produce(_ source: ActiveSource, rate: Double = 48000, channels: Int = 2) {
        core.producer.access {
            $0 = ProducerState(source: source, channels: channels, sampleRate: rate, chunk: block, hasSignal: true)
        }
    }

    /// Writes stereo frames, `value` given the running frame number.
    func write(_ ring: OpaquePointer, frames: Int = block, _ value: (Int) -> Float) {
        var samples = [Float](repeating: 0, count: frames * 8)
        for n in 0..<frames {
            let x = value(written + n)
            samples[n * 8] = x
            samples[n * 8 + 1] = x
        }
        written += frames
        #expect(llc_ring_write(ring, samples, UInt32(frames)) == UInt32(frames))
    }

    /// One output callback. Returns the first channel.
    @discardableResult
    func render() -> [Float] {
        data.update(repeating: 0.123, count: block * outputs) // stale content must not survive
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: UInt32(outputs), mDataByteSize: UInt32(block * outputs * 4), mData: UnsafeMutableRawPointer(data)))
        withUnsafeMutablePointer(to: &list) { renderer.render(UnsafeMutableAudioBufferListPointer($0)) }
        let first = (0..<block).map { data[$0 * outputs] }
        for x in first {
            largestStep = max(largestStep, abs(x - previous))
            previous = x
        }
        return first
    }

    var isExactlySilent: Bool { (0..<block * outputs).allSatisfy { data[$0] == 0 } }

    func resetSteps() { largestStep = 0 }
}

private func dc(_ level: Float) -> (Int) -> Float { { _ in level } }

/// Feeds `level` for a number of blocks and returns the last output block.
@discardableResult
private func play(_ h: Harness, _ level: Float = 0.5, blocks: Int = 20) -> [Float] {
    var last: [Float] = []
    for _ in 0..<blocks {
        h.write(h.core.pcmRing, dc(level))
        last = h.render()
    }
    return last
}

struct RendererTests {
    @Test func silentSourceGivesExactZeros() throws {
        let h = try Harness()
        h.produce(.silent)
        for _ in 0..<10 {
            h.write(h.core.pcmRing, dc(0.5))
            h.write(h.core.decodedRing, dc(0.5))
            h.render()
            #expect(h.isExactlySilent)
        }
        #expect(llc_ring_fill(h.core.pcmRing) == 0)
    }

    @Test(arguments: [false, true])
    func decodedGivesExactZerosWithoutAUsableDecoder(failed: Bool) throws {
        let h = try Harness()
        h.produce(.decoded)
        h.core.decoder.access {
            // Before the first block there is no rate yet; after a failure there is.
            $0 = DecoderState(channels: failed ? 2 : 0, sampleRate: failed ? 48000 : 0, failed: failed)
        }
        for _ in 0..<10 {
            h.write(h.core.pcmRing, dc(0.5))
            h.write(h.core.decodedRing, dc(0.5))
            h.render()
            #expect(h.isExactlySilent)
        }
    }

    @Test func playsAToneAtItsLevel() throws {
        let h = try Harness()
        h.produce(.pcm)
        let sine = { (n: Int) in Float(0.5 * sin(2 * .pi * 1000 * Double(n) / 48000)) }
        var out: [Float] = []
        for i in 0..<60 {
            h.write(h.core.pcmRing, sine)
            let rendered = h.render()
            if i >= 20 { out += rendered }
        }
        let rms = (out.reduce(0) { $0 + Double($1 * $1) } / Double(out.count)).squareRoot()
        #expect(abs(rms - 0.5 / 2.0.squareRoot()) < 0.005)
        #expect(abs(out.map(abs).max()! - 0.5) < 0.01)
        #expect(h.rendered.underruns == 0)
        #expect(abs(h.rendered.peaks[0] - 0.5) < 0.01)
    }

    /// A constant input makes any gain jump visible as a sample step.
    @Test func muteAndVolumeRampWithoutJumps() throws {
        let h = try Harness()
        h.produce(.pcm)
        var settings = AudioSettings()
        func change(_ level: Float) {
            h.core.apply(settings, outputChannels: 2, labels: [], stereoPair: (0, 1))
            let out = play(h)
            #expect(out.allSatisfy { abs($0 - level) < 1e-4 }, "level \(level)")
        }
        change(0.5) // includes the fade in
        settings.isMuted = true
        change(0)
        #expect(h.isExactlySilent)
        settings.isMuted = false
        change(0.5)
        settings.volume = 0.25
        change(0.125)
        settings.volume = 1
        change(0.5)
        // A 5 ms ramp from 0 to 0.5 steps by about 0.002.
        #expect(h.largestStep < 0.005)
    }

    @Test func underrunIsCountedAndRecovered() throws {
        let h = try Harness()
        h.produce(.pcm)
        play(h)
        #expect(h.rendered.underruns == 0)
        for _ in 0..<8 { h.render() }
        #expect(h.isExactlySilent)
        #expect(h.rendered.underruns == 1)
        let out = play(h)
        #expect(out.allSatisfy { abs($0 - 0.5) < 1e-4 })
        #expect(h.rendered.underruns == 1)
    }

    @Test func switchingToDecodedHasNoJump() throws {
        let h = try Harness()
        h.produce(.pcm)
        play(h)
        h.resetSteps()
        // The bitstream starts: the input stops writing PCM and the decoder takes over.
        h.produce(.decoded)
        h.core.decoder.access { $0 = DecoderState(channels: 2, sampleRate: 48000, failed: false) }
        var last: [Float] = []
        for _ in 0..<30 {
            h.write(h.core.decodedRing, dc(0.3))
            last = h.render()
        }
        #expect(h.rendered.source == .decoded)
        #expect(last.allSatisfy { abs($0 - 0.3) < 1e-4 })
        // The resampler delays by 8 frames, so the new signal appears with the fade-in already at 9/240.
        #expect(h.largestStep < 0.012, "step \(h.largestStep)")
    }

    // 30 minutes through the real Renderer is about 86 million frames, far too slow unoptimised.
    // Needs a release build that compiles (see AudioSession.asAudioError). Run with: swift test -c release -Xswiftc -enable-testing --filter clockDrift
    @Test(.enabled(if: soakEnabled), arguments: [150.0, -150.0])
    func clockDriftOverThirtyMinutes(ppm: Double) throws {
        let h = try Harness()
        h.produce(.pcm)
        let samples = [Float](repeating: 0.25, count: block * 8)
        let inputRate = 48000 * (1 + ppm / 1e6)
        let renders = 30 * 60 * 48000 / block
        let second = 48000 / block
        var produced = 0.0
        var underrunsAtTen = 0
        var early: UInt32 = 0, late: UInt32 = 0
        var correction = 0.0, corrections = 0.0
        for i in 0..<renders {
            produced += Double(block) * inputRate / 48000
            while produced >= Double(block) {
                _ = llc_ring_write(h.core.pcmRing, samples, UInt32(block))
                produced -= Double(block)
            }
            let fill = llc_ring_fill(h.core.pcmRing)
            if i >= 60 * second, i < 360 * second { early = max(early, fill) }
            if i >= renders - 300 * second { late = max(late, fill) }
            h.render()
            // The correction swings as the block phases slide; only its average is the clock difference.
            if i >= 60 * second {
                correction += h.rendered.driftPPM
                corrections += 1
            }
            if i == 10 * second { underrunsAtTen = h.rendered.underruns }
        }
        let state = h.rendered
        #expect(state.underruns == underrunsAtTen)
        #expect(late <= early + 64, "fill \(early) -> \(late)")
        #expect(late < 4096)
        let mean = correction / corrections
        #expect(abs(mean - ppm) < 20, "mean correction \(mean)")
    }
}

private var soakEnabled: Bool {
    #if DEBUG
    ProcessInfo.processInfo.environment["LLC_SOAK"] != nil
    #else
    true
    #endif
}
