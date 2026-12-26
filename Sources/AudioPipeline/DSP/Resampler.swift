import Foundation

/// Streaming fractional resampler: 16-point Kaiser windowed sinc, interpolated between table phases.
/// Everything is allocated at init; `inputNeeded`, `append` and `process` are real-time safe.
final class Resampler {
    static let taps = 16
    static let phases = 256
    /// Input frames of delay.
    static let latencyFrames = taps / 2

    let channels: Int
    private let capacity: Int
    private let buffer: UnsafeMutablePointer<Float>
    private let table: UnsafeMutablePointer<Float>
    private var count = 0
    private var position = 0.0
    private var cutoff = -1.0

    init(channels: Int, capacity: Int = 16384) {
        self.channels = channels
        self.capacity = capacity
        buffer = .allocate(capacity: capacity * channels)
        table = .allocate(capacity: (Self.phases + 1) * Self.taps)
        configure(nominalRatio: 1)
    }

    deinit { buffer.deallocate(); table.deallocate() }

    /// `nominalRatio` is input rate over output rate. Above 1 the filter also removes what would alias.
    func configure(nominalRatio: Double) {
        let wanted = nominalRatio > 1.001 ? 0.92 / nominalRatio : 1
        if wanted != cutoff { cutoff = wanted; buildTable() }
        reset()
    }

    func reset() {
        count = Self.taps - 1
        position = Double(Self.taps / 2 - 1)
        buffer.initialize(repeating: 0, count: count * channels)
    }

    /// New input frames required before `process` can produce `output` frames.
    func inputNeeded(output: Int, ratio: Double) -> Int {
        guard output > 0 else { return 0 }
        let last = Int(position + Double(output - 1) * ratio)
        return max(0, last + Self.taps / 2 + 1 - count)
    }

    /// Output frames possible after appending `available` more input frames.
    func outputPossible(available: Int, ratio: Double) -> Int {
        let limit = Double(count + available - Self.taps / 2) - position
        guard limit > 0 else { return 0 }
        var n = Int((limit / ratio).rounded(.up))
        while n > 0 && inputNeeded(output: n, ratio: ratio) > available { n -= 1 }
        return n
    }

    /// Space for `frames` interleaved input frames. Follow with `commit`.
    func inputPointer(frames: Int) -> UnsafeMutablePointer<Float>? {
        count + frames <= capacity ? buffer + count * channels : nil
    }

    func commit(frames: Int) { count += frames }

    func process(into output: UnsafeMutablePointer<Float>, frames: Int, ratio: Double) {
        let half = Self.taps / 2
        for n in 0..<frames {
            let index = Int(position)
            let scaled = (position - Double(index)) * Double(Self.phases)
            let phase = Int(scaled)
            let blend = Float(scaled - Double(phase))
            let row = table + phase * Self.taps
            let next = row + Self.taps
            let source = buffer + (index - half + 1) * channels
            let out = output + n * channels
            for c in 0..<channels { out[c] = 0 }
            for t in 0..<Self.taps {
                let h = row[t] + (next[t] - row[t]) * blend
                for c in 0..<channels { out[c] += h * source[t * channels + c] }
            }
            position += ratio
        }
        let drop = min(count, max(0, Int(position) - half + 1))
        if drop > 0 {
            count -= drop
            position -= Double(drop)
            memmove(buffer, buffer + drop * channels, count * channels * MemoryLayout<Float>.stride)
        }
    }

    private func buildTable() {
        let half = Double(Self.taps / 2)
        let beta = 8.0
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > sum * 1e-12 { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; k += 1 }
            return sum
        }
        let norm = bessel(beta)
        for p in 0...Self.phases {
            let row = table + p * Self.taps
            let fraction = Double(p) / Double(Self.phases)
            var total = 0.0
            for t in 0..<Self.taps {
                let x = Double(t) - (half - 1) - fraction
                let arg = Double.pi * x * cutoff
                let sinc = abs(arg) < 1e-9 ? 1 : sin(arg) / arg
                let r = x / half
                let window = abs(r) >= 1 ? 0 : bessel(beta * (1 - r * r).squareRoot()) / norm
                let h = sinc * cutoff * window
                row[t] = Float(h)
                total += h
            }
            for t in 0..<Self.taps { row[t] /= Float(total) }
        }
    }
}
