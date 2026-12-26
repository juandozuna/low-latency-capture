import CoreAudio
import LLCCore

/// Consumer side: the output IOProc. Pulls from a ring, resamples against clock drift, routes and ramps.
final class Renderer {
    static let maxFrames = 8192
    private static let decodedChunk = 1536
    /// Covers the drift that builds up before the controller has learned the clock difference.
    private static let marginFrames = 96

    private let core: AudioCore
    private let outputRate: Double
    private let hostTime: @convention(c) () -> UInt64
    private let resampler = Resampler(channels: ChannelMap.slots, capacity: 1 << 16)
    private let wide = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames * ChannelMap.slots)
    private let mixed = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames * ChannelMap.maxOutputs)
    private let matrices = UnsafeMutablePointer<Float>.allocate(capacity: 3 * AudioCore.matrixStride)

    private var parameters = RenderParameters()
    private var producer = ProducerState()
    private var decoder = DecoderState()
    private var state = RenderState()
    private var drift = llc_drift()
    private var gate: Ramp
    private var volume: Ramp
    private var limiter: Limiter
    private var meter = PeakMeter()
    private var offsetFrames = 0
    private var primed = false
    private var resync = false
    /// Seconds per host tick. Read here once, never on the real-time thread.
    private let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()
    /// Extra fill earned by underruns, per source.
    private var extraPCM = 0
    private var extraDecoded = 0

    init(core: AudioCore, outputRate: Double, hostTime: @escaping @convention(c) () -> UInt64 = mach_absolute_time) {
        self.hostTime = hostTime
        self.core = core
        self.outputRate = outputRate
        gate = Ramp(sampleRate: outputRate)
        volume = Ramp(sampleRate: outputRate)
        limiter = Limiter(sampleRate: outputRate)
        matrices.initialize(repeating: 0, count: 3 * AudioCore.matrixStride)
    }

    deinit {
        wide.deallocate()
        mixed.deallocate()
        matrices.deallocate()
    }

    /// Real-time.
    func render(_ list: UnsafeMutableAudioBufferListPointer) {
        var frames = Self.maxFrames
        var outputs = 0
        for buffer in list where buffer.mNumberChannels > 0 {
            guard let data = buffer.mData else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
            frames = min(frames, Int(buffer.mDataByteSize) / (Int(buffer.mNumberChannels) * MemoryLayout<Float>.stride))
            outputs += Int(buffer.mNumberChannels)
        }
        guard frames > 0, outputs > 0 else { return }

        refresh()
        let wanted = wantedSource()
        let wantedOffset = Int(parameters.offsetSeconds * wanted.rate)
        var switching = wanted.source != state.source || wanted.rate != state.sampleRate
            || wanted.channels != state.channels || wantedOffset != offsetFrames

        if (switching || resync) && (!primed || gate.value == 0) {
            if switching {
                state.source = wanted.source
                state.sampleRate = wanted.rate
                state.channels = wanted.channels
                offsetFrames = wantedOffset
                resampler.configure(nominalRatio: wanted.rate > 0 ? wanted.rate / outputRate : 1)
                flush(core.pcmRing)
                flush(core.decodedRing)
                switching = false
            }
            primed = false
            resync = false
            gate.value = 0
        }

        let dt = Double(frames) / outputRate
        guard state.source != .silent else {
            flush(core.pcmRing)
            flush(core.decodedRing)
            idle(decay: dt)
            return
        }
        let ring = state.source == .pcm ? core.pcmRing : core.decodedRing
        flush(state.source == .pcm ? core.decodedRing : core.pcmRing)

        let nominal = state.sampleRate / outputRate
        let chunk = state.source == .decoded ? Self.decodedChunk : producer.chunk
        let extra = state.source == .decoded ? extraDecoded : extraPCM
        let target = min(Int(AudioCore.ringCapacity) - Self.maxFrames,
                         chunk + Int((Double(frames) * nominal).rounded(.up)) + Self.marginFrames + offsetFrames + extra)
        var fill = Int(llc_ring_fill(ring))

        if !primed {
            guard fill >= target, !switching else { return idle(decay: dt) }
            // Start exactly where the controller wants to be, or it first drains the reserve and overshoots.
            let start = target - Int(pendingFrames())
            llc_ring_drop(ring, UInt32(fill - start))
            fill = start
            llc_drift_init(&drift, Double(target))
            resampler.reset()
            state.ringFrames = Double(target)
            primed = true
        } else if fill > target + 2 * chunk + Int(state.sampleRate / 20) {
            resync = true
        }

        drift.target_fill_frames = Double(target)
        // Audio arrives in whole blocks. Without counting the part of the next block that has already been
        // recorded, the fill would swing by a block as the two clocks slide past each other.
        let correction = llc_drift_update(&drift, Double(fill) + pendingFrames(), dt)
        let ratio = nominal * correction

        var count = frames
        var needed = resampler.inputNeeded(output: count, ratio: ratio)
        let starved = fill < needed
        if starved {
            count = resampler.outputPossible(available: fill, ratio: ratio)
            needed = resampler.inputNeeded(output: count, ratio: ratio)
        }
        guard let input = resampler.inputPointer(frames: needed) else {
            primed = false
            return idle(decay: dt)
        }
        let got = Int(llc_ring_read(ring, input, UInt32(needed)))
        (input + got * ChannelMap.slots).update(repeating: 0, count: (needed - got) * ChannelMap.slots)
        resampler.commit(frames: needed)
        resampler.process(into: wide, frames: count, ratio: ratio)
        meter.process(wide, frames: count, decay: Float(exp(-dt / 0.3)))

        mix(frames: count, outputs: min(outputs, ChannelMap.maxOutputs), gateTarget: switching || resync ? 0 : 1,
            fadeOut: starved)
        scatter(into: list, frames: count, outputs: min(outputs, ChannelMap.maxOutputs))

        if starved {
            primed = false
            gate.value = 0
            if !switching {
                state.underruns += 1
                let step = max(chunk / 2, Self.marginFrames)
                let limit = Int(state.sampleRate / 10)
                if state.source == .decoded { extraDecoded = min(limit, extraDecoded + step) }
                else { extraPCM = min(limit, extraPCM + step) }
            }
        }
        state.ringFrames += (Double(fill) - state.ringFrames) * min(1, dt / 0.5)
        state.driftPPM = (correction - 1) * 1_000_000
        state.peaks = meter.peaks
        publish()
    }

    private func pendingFrames() -> Double {
        guard state.source == .pcm, producer.writtenAt > 0 else { return 0 }
        let now = hostTime()
        let elapsed = now > producer.writtenAt ? Double(now - producer.writtenAt) * secondsPerTick : 0
        return min(elapsed * state.sampleRate, Double(producer.chunk))
    }

    private func refresh() {
        core.parameters.tryAccess { value in
            if value.generation != parameters.generation {
                matrices.update(from: core.matrices, count: 3 * AudioCore.matrixStride)
            }
            parameters = value
        }
        core.producer.tryAccess { producer = $0 }
        core.decoder.tryAccess { decoder = $0 }
    }

    private func wantedSource() -> (source: ActiveSource, rate: Double, channels: Int) {
        switch producer.source {
        case .pcm where producer.sampleRate > 0:
            return (.pcm, producer.sampleRate, producer.channels)
        case .decoded where decoder.sampleRate > 0 && !decoder.failed:
            return (.decoded, decoder.sampleRate, decoder.channels)
        default:
            return (.silent, 0, 0)
        }
    }

    private func flush(_ ring: OpaquePointer) {
        llc_ring_drop(ring, llc_ring_fill(ring))
    }

    private func idle(decay dt: Double) {
        meter.process(wide, frames: 0, decay: Float(exp(-dt / 0.3)))
        state.peaks = meter.peaks
        state.ringFrames = 0
        state.driftPPM = 0
        publish()
    }

    private func publish() {
        let latest = state
        core.rendered.tryAccess { $0 = latest }
    }

    private func mix(frames: Int, outputs: Int, gateTarget: Float, fadeOut: Bool) {
        let matrix = matrices + AudioCore.matrixIndex(channels: state.channels) * AudioCore.matrixStride
        let level = parameters.isMuted ? 0 : parameters.volume
        for frame in 0..<frames {
            let source = wide + frame * ChannelMap.slots
            let target = mixed + frame * outputs
            var peak: Float = 0
            for output in 0..<outputs {
                let gains = matrix + output * ChannelMap.slots
                var sum: Float = 0
                for slot in 0..<ChannelMap.slots { sum += gains[slot] * source[slot] }
                target[output] = sum
                peak = max(peak, abs(sum))
            }
            var gain = limiter.gain(forPeak: peak) * volume.next(toward: level) * gate.next(toward: gateTarget)
            if fadeOut { gain *= Float(frames - 1 - frame) / Float(frames) }
            for output in 0..<outputs { target[output] *= gain }
        }
    }

    private func scatter(into list: UnsafeMutableAudioBufferListPointer, frames: Int, outputs: Int) {
        var base = 0
        for buffer in list where buffer.mNumberChannels > 0 {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = Int(buffer.mNumberChannels)
            for channel in 0..<count where base + channel < outputs {
                for frame in 0..<frames { data[frame * count + channel] = mixed[frame * outputs + base + channel] }
            }
            base += count
        }
    }
}
