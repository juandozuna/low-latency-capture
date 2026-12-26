import CaptureContracts
import Darwin
import LLCCore

enum ActiveSource: Int32 { case silent, pcm, decoded }

/// Written by whoever produces audio (input IOProc or NDI thread).
struct ProducerState {
    var source = ActiveSource.silent
    var channels = 2
    var sampleRate = 0.0
    /// Largest block written so far, in frames.
    var chunk = 0
    /// Host time of the last write, so the reader can tell how far into the next block it is.
    var writtenAt: UInt64 = 0
    var bitstream = LLC_BITSTREAM_NONE
    var hasSignal = false
}

/// Written by the decode thread.
struct DecoderState {
    var channels = 0
    var sampleRate = 0.0
    var failed = false
}

/// Written by the control thread.
struct RenderParameters {
    var volume: Float = 1
    var isMuted = false
    var offsetSeconds = 0.0
    var generation = 0
}

/// Written by the output IOProc.
struct RenderState {
    var peaks = SIMD8<Float>(repeating: 0)
    var source = ActiveSource.silent
    var channels = 0
    var sampleRate = 0.0
    var ringFrames = 0.0
    var driftPPM = 0.0
    var underruns = 0
}

/// Everything the threads of one running session share.
final class AudioCore {
    static let ringCapacity: UInt32 = 1 << 17
    static let matrixStride = ChannelMap.maxOutputs * ChannelMap.slots

    let pcmRing: OpaquePointer
    let decodedRing: OpaquePointer
    let bursts: BurstPipe
    let producer = Shared(ProducerState())
    let decoder = Shared(DecoderState())
    let parameters = Shared(RenderParameters())
    let rendered = Shared(RenderState())
    /// One output matrix per source layout (2, 6, 8). Guarded by the `parameters` lock.
    let matrices = UnsafeMutablePointer<Float>.allocate(capacity: 3 * matrixStride)
    private(set) var burstSignal = semaphore_t()

    init() throws {
        guard let pcm = llc_ring_create(UInt32(ChannelMap.slots), Self.ringCapacity) else {
            throw AudioEngineError.system(operation: "allocate audio ring", status: KERN_RESOURCE_SHORTAGE)
        }
        guard let decoded = llc_ring_create(UInt32(ChannelMap.slots), Self.ringCapacity), let bursts = BurstPipe() else {
            llc_ring_destroy(pcm)
            throw AudioEngineError.system(operation: "allocate audio ring", status: KERN_RESOURCE_SHORTAGE)
        }
        let status = semaphore_create(mach_task_self_, &burstSignal, SYNC_POLICY_FIFO, 0)
        guard status == KERN_SUCCESS else {
            llc_ring_destroy(pcm)
            llc_ring_destroy(decoded)
            throw AudioEngineError.system(operation: "create decoder semaphore", status: status)
        }
        pcmRing = pcm
        decodedRing = decoded
        self.bursts = bursts
        matrices.initialize(repeating: 0, count: 3 * Self.matrixStride)
    }

    deinit {
        semaphore_destroy(mach_task_self_, burstSignal)
        llc_ring_destroy(pcmRing)
        llc_ring_destroy(decodedRing)
        matrices.deallocate()
    }

    static func matrixIndex(channels: Int) -> Int { channels >= 8 ? 2 : channels >= 6 ? 1 : 0 }

    /// Control thread. Applies volume, mute, delay and channel routing without interrupting sound.
    func apply(_ settings: AudioSettings, outputChannels: Int, labels: [UInt32], stereoPair: (Int, Int)) {
        let built = [2, 6, 8].map {
            ChannelMap.outputMatrix(source: $0, outputs: outputChannels, labels: labels,
                                    stereoPair: stereoPair, mode: settings.downmix)
        }
        parameters.access { value in
            for (index, matrix) in built.enumerated() {
                let target = matrices + index * Self.matrixStride
                target.update(repeating: 0, count: Self.matrixStride)
                for output in 0..<matrix.outputs {
                    for input in 0..<matrix.inputs {
                        target[output * ChannelMap.slots + input] = matrix[output, input]
                    }
                }
            }
            value.volume = Float(min(1, max(0, settings.volume)))
            value.isMuted = settings.isMuted
            // Video is never delayed, so audio cannot be advanced below its minimum.
            value.offsetSeconds = min(1, max(0, settings.offsetMilliseconds / 1000))
            value.generation += 1
        }
    }
}
