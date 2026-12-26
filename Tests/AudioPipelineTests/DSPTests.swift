import Foundation
import Testing
@testable import AudioPipeline

/// Feeds a sine through the resampler in small blocks, as the output callback does.
private func resample(frequency: Double, inputRate: Double, outputRate: Double, block: Int, frames: Int) -> [Float] {
    let resampler = Resampler(channels: 1)
    let ratio = inputRate / outputRate
    resampler.configure(nominalRatio: ratio)
    var written = 0
    var output = [Float]()
    var chunk = [Float](repeating: 0, count: block)
    while output.count < frames {
        let needed = resampler.inputNeeded(output: block, ratio: ratio)
        let pointer = resampler.inputPointer(frames: needed)!
        for i in 0..<needed {
            pointer[i] = Float(0.5 * sin(2 * .pi * frequency * Double(written + i) / inputRate))
        }
        written += needed
        resampler.commit(frames: needed)
        chunk.withUnsafeMutableBufferPointer { resampler.process(into: $0.baseAddress!, frames: block, ratio: ratio) }
        output += chunk
    }
    return output
}

/// Largest deviation from the best-fitting sine of that frequency, skipping the start-up.
private func residual(_ samples: [Float], frequency: Double, rate: Double) -> Double {
    let body = Array(samples.dropFirst(256))
    var s = 0.0, c = 0.0
    for (i, x) in body.enumerated() {
        let phase = 2 * .pi * frequency * Double(i) / rate
        s += Double(x) * sin(phase)
        c += Double(x) * cos(phase)
    }
    s *= 2 / Double(body.count)
    c *= 2 / Double(body.count)
    return body.enumerated().map { i, x in
        let phase = 2 * .pi * frequency * Double(i) / rate
        return abs(Double(x) - s * sin(phase) - c * cos(phase))
    }.max()!
}

struct ResamplerTests {
    @Test(arguments: [(48000.0, 48000.0), (48000, 44100), (44100, 48000), (48000, 96000), (48000, 47995)])
    func toneStaysCleanAndContinuous(rates: (Double, Double)) {
        // A whole number of cycles in the measured window keeps the fit exact.
        let frames = 256 + Int(rates.1.rounded()) / 10
        let output = resample(frequency: 1000, inputRate: rates.0, outputRate: rates.1, block: 128, frames: frames)
        #expect(residual(Array(output.prefix(frames)), frequency: 1000, rate: rates.1) < 0.002)
    }

    @Test func blockSizeDoesNotChangeTheSignal() {
        let a = resample(frequency: 997, inputRate: 48000, outputRate: 44100, block: 64, frames: 1920)
        let b = resample(frequency: 997, inputRate: 48000, outputRate: 44100, block: 480, frames: 1920)
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 1e-5 })
    }

    @Test func outputPossibleMatchesInputNeeded() {
        let resampler = Resampler(channels: 2)
        let n = resampler.outputPossible(available: 100, ratio: 1.001)
        #expect(n > 0)
        #expect(resampler.inputNeeded(output: n, ratio: 1.001) <= 100)
        #expect(resampler.inputNeeded(output: n + 1, ratio: 1.001) > 100)
    }
}

struct DynamicsTests {
    @Test func int16SurvivesTheFloatRoundTrip() {
        for value in Int(Int16.min)...Int(Int16.max) {
            #expect(SampleConversion.int16(Float(value) / 32768) == Int16(value))
        }
        #expect(SampleConversion.int16(1.5) == .max)
        #expect(SampleConversion.int16(-1.5) == .min)
    }

    @Test func rampMovesInSmallStepsAndArrives() {
        var ramp = Ramp(value: 0, rampSeconds: 0.005, sampleRate: 48000)
        var previous: Float = 0
        for _ in 0..<241 {
            let value = ramp.next(toward: 1)
            #expect(value - previous <= 1.0 / 240 + 1e-6)
            previous = value
        }
        #expect(previous == 1)
        #expect(ramp.next(toward: 0) < 1)
    }

    @Test func limiterNeverExceedsFullScale() {
        var limiter = Limiter()
        #expect(limiter.gain(forPeak: 0.9) == 1)
        #expect(2.4 * limiter.gain(forPeak: 2.4) <= 1.000001)
        #expect(limiter.gain(forPeak: 0.1) < 1)
    }

    @Test func metersDecay() {
        var meter = PeakMeter()
        var frame = [Float](repeating: 0, count: 8)
        frame[2] = -0.8
        meter.process(frame, frames: 1, decay: 0.5)
        #expect(meter.peaks[2] == 0.8)
        meter.process([Float](repeating: 0, count: 8), frames: 1, decay: 0.5)
        #expect(meter.peaks[2] == 0.4)
    }

    @Test func latencyAddsBothDevicesAndTheRing() {
        let input = DeviceLatency(device: 48, safetyOffset: 24, stream: 24, buffer: 96)
        let output = DeviceLatency(device: 0, safetyOffset: 0, stream: 0, buffer: 441)
        let ms = Latency.milliseconds(input: input, inputRate: 48000, ringFrames: 240, sourceRate: 48000,
                                      output: output, outputRate: 44100)
        #expect(abs(ms - 19) < 1e-9)
    }
}
