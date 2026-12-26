/// Linear gain ramp, used so volume, mute and source switches do not click.
struct Ramp {
    var value: Float
    var step: Float

    init(value: Float = 0, rampSeconds: Double = 0.005, sampleRate: Double = 48000) {
        self.value = value
        step = Float(1 / max(1, rampSeconds * sampleRate))
    }

    mutating func next(toward target: Float) -> Float {
        if value < target { value = min(target, value + step) }
        else if value > target { value = max(target, value - step) }
        return value
    }
}

/// Clip protection for downmixes: instant attack, slow release, transparent below full scale.
struct Limiter {
    private(set) var gain: Float = 1
    var release: Float

    init(releaseSeconds: Double = 0.2, sampleRate: Double = 48000) {
        release = Float(1 / max(1, releaseSeconds * sampleRate))
    }

    /// `peak` is the largest magnitude of the frame. Returns the gain to apply to that frame.
    mutating func gain(forPeak peak: Float) -> Float {
        gain = min(1, gain + release)
        if peak * gain > 1 { gain = 1 / peak }
        return gain
    }
}

/// Peak per WAVE slot with exponential fall-off.
struct PeakMeter {
    private(set) var peaks = SIMD8<Float>(repeating: 0)

    /// `samples` is interleaved with 8 slots per frame. `decay` applies once to the previous peaks.
    mutating func process(_ samples: UnsafePointer<Float>, frames: Int, decay: Float) {
        peaks *= decay
        for frame in 0..<frames {
            for slot in 0..<8 {
                peaks[slot] = max(peaks[slot], min(1, abs(samples[frame * 8 + slot])))
            }
        }
    }
}

enum SampleConversion {
    /// The HAL turns Int16 into Float32 as x / 32768, so this gets the original bits back at unity gain.
    @inline(__always) static func int16(_ sample: Float) -> Int16 {
        let scaled = (sample * 32768).rounded()
        if scaled >= 32767 { return 32767 }
        if scaled <= -32768 { return -32768 }
        return scaled.isNaN ? 0 : Int16(scaled)
    }
}

/// Delay a device adds, in frames at its own rate.
struct DeviceLatency: Equatable {
    var device = 0
    var safetyOffset = 0
    var stream = 0
    var buffer = 0
    var frames: Int { device + safetyOffset + stream + buffer }
}

enum Latency {
    static func milliseconds(input: DeviceLatency, inputRate: Double, ringFrames: Double, sourceRate: Double,
                             output: DeviceLatency, outputRate: Double) -> Double {
        func ms(_ frames: Double, _ rate: Double) -> Double { rate > 0 ? frames * 1000 / rate : 0 }
        return ms(Double(input.frames), inputRate) + ms(ringFrames, sourceRate) + ms(Double(output.frames), outputRate)
    }
}
