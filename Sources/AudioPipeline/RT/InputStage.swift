import CoreAudio
import Darwin
import LLCCore

/// Producer side: input IOProc (PCM and Dolby detection) or the NDI thread (PCM).
final class InputStage {
    static let maxFrames = 8192
    /// Frames without a sync word needed before 2-channel input is trusted as PCM.
    /// Longer than one AC-3 burst period (1536), so joining mid-stream does not play payload as noise.
    static let holdoffFrames = 4096

    private let core: AudioCore
    private let sampleRate: Double
    private let scanner: OpaquePointer
    private let wide = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames * ChannelMap.slots)
    private let stereo = UnsafeMutablePointer<Int16>.allocate(capacity: maxFrames * 2)
    private var quietFrames = 0
    private var state = ProducerState()

    init?(core: AudioCore, sampleRate: Double) {
        guard let scanner = llc_iec61937_create() else { return nil }
        self.core = core
        self.sampleRate = sampleRate
        self.scanner = scanner
    }

    deinit {
        llc_iec61937_destroy(scanner)
        wide.deallocate()
        stereo.deallocate()
    }

    /// Real-time. Audio from the HAL input device.
    func process(_ list: UnsafeMutableAudioBufferListPointer) {
        var total = 0
        var frames = Self.maxFrames
        for buffer in list where buffer.mNumberChannels > 0 && buffer.mData != nil {
            total += Int(buffer.mNumberChannels)
            frames = min(frames, Int(buffer.mDataByteSize) / (Int(buffer.mNumberChannels) * MemoryLayout<Float>.stride))
        }
        guard total > 0, frames > 0 else { return }

        let channels = ChannelMap.layoutChannels(total)
        wide.update(repeating: 0, count: frames * ChannelMap.slots)
        var slot = 0
        for buffer in list where buffer.mNumberChannels > 0 {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = Int(buffer.mNumberChannels)
            for channel in 0..<count where slot + channel < channels {
                for frame in 0..<frames { wide[frame * ChannelMap.slots + slot + channel] = data[frame * count + channel] }
            }
            slot += count
        }
        if total == 1 {
            for frame in 0..<frames { wide[frame * ChannelMap.slots + 1] = wide[frame * ChannelMap.slots] }
        }

        var bitstream = LLC_BITSTREAM_NONE
        var suspect = false
        if total == 2 && Self.canCarryBitstream(sampleRate) {
            for frame in 0..<frames {
                stereo[frame * 2] = SampleConversion.int16(wide[frame * ChannelMap.slots])
                stereo[frame * 2 + 1] = SampleConversion.int16(wide[frame * ChannelMap.slots + 1])
            }
            llc_iec61937_push(scanner, stereo, frames, { context, kind, payload, size in
                let stage = Unmanaged<InputStage>.fromOpaque(context!).takeUnretainedValue()
                stage.burst(kind: kind, payload: payload, size: size)
            }, Unmanaged.passUnretained(self).toOpaque())
            bitstream = llc_iec61937_current(scanner)
            suspect = llc_iec61937_suspect(scanner)
            if suspect || bitstream != LLC_BITSTREAM_NONE {
                quietFrames = 0
            } else {
                quietFrames = min(Self.holdoffFrames, quietFrames + frames)
            }
        } else {
            quietFrames = Self.holdoffFrames
        }

        let source: ActiveSource
        if bitstream == LLC_BITSTREAM_AC3 || bitstream == LLC_BITSTREAM_EAC3 {
            source = .decoded
        } else if bitstream == LLC_BITSTREAM_NONE && !suspect && quietFrames >= Self.holdoffFrames {
            source = .pcm
            _ = llc_ring_write(core.pcmRing, wide, UInt32(frames))
        } else {
            source = .silent
        }
        publish(source: source, channels: channels, rate: sampleRate, frames: frames, bitstream: bitstream)
    }

    /// NDI thread. Interleaved float in WAVE order.
    func receive(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double) {
        guard frames > 0, channels > 0, sampleRate > 0 else { return }
        let layout = ChannelMap.layoutChannels(channels)
        var done = 0
        while done < frames {
            let count = min(Self.maxFrames, frames - done)
            wide.update(repeating: 0, count: count * ChannelMap.slots)
            for frame in 0..<count {
                let source = samples + (done + frame) * channels
                for slot in 0..<min(channels, layout) { wide[frame * ChannelMap.slots + slot] = source[slot] }
                if channels == 1 { wide[frame * ChannelMap.slots + 1] = source[0] }
            }
            _ = llc_ring_write(core.pcmRing, wide, UInt32(count))
            done += count
        }
        publish(source: .pcm, channels: layout, rate: sampleRate, frames: min(frames, Self.maxFrames),
                bitstream: LLC_BITSTREAM_NONE)
    }

    static func canCarryBitstream(_ rate: Double) -> Bool {
        // 176.4 and 192 kHz are how IEC 61937 carries Dolby Digital Plus.
        rate == 32000 || rate == 44100 || rate == 48000 || rate == 176400 || rate == 192000
    }

    private func publish(source: ActiveSource, channels: Int, rate: Double, frames: Int, bitstream: llc_bitstream_kind) {
        if state.sampleRate != rate { state.chunk = 0 }
        state.source = source
        state.channels = channels
        state.sampleRate = rate
        state.chunk = max(state.chunk, frames)
        state.bitstream = bitstream
        state.hasSignal = true
        state.writtenAt = mach_absolute_time()
        let latest = state
        core.producer.tryAccess { $0 = latest }
    }

    private func burst(kind: llc_bitstream_kind, payload: UnsafePointer<UInt8>?, size: Int) {
        guard kind == LLC_BITSTREAM_AC3 || kind == LLC_BITSTREAM_EAC3, let payload else { return }
        if core.bursts.push(kind: UInt32(kind.rawValue), payload: payload, size: size) {
            semaphore_signal(core.burstSignal)
        }
    }
}
