import CaptureContracts
import Darwin
import Foundation
import LLCCore

/// Decodes queued bursts away from the real-time threads.
final class DecodeThread {
    private let core: AudioCore
    private let onFailure: @Sendable (AudioEngineError) -> Void
    private let running = Shared(true)
    private let finished = DispatchSemaphore(value: 0)

    init(core: AudioCore, onFailure: @escaping @Sendable (AudioEngineError) -> Void) {
        self.core = core
        self.onFailure = onFailure
        let thread = Thread { [self] in
            run()
            finished.signal()
        }
        thread.name = "audio.dolby-decoder"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Blocks until the thread is done with `core`.
    func stop() {
        running.access { $0 = false }
        semaphore_signal(core.burstSignal)
        finished.wait()
    }

    private func run() {
        let decoder = DolbyDecoder()
        let payload = UnsafeMutablePointer<UInt8>.allocate(capacity: BurstPipe.maxPayload)
        let decoded = UnsafeMutablePointer<Float>.allocate(capacity: DolbyDecoder.maxFrames * ChannelMap.slots)
        defer {
            payload.deallocate()
            decoded.deallocate()
        }
        var last = DispatchTime.now()
        var failed = false

        while running.access({ $0 }) {
            let status = semaphore_timedwait(core.burstSignal, mach_timespec_t(tv_sec: 0, tv_nsec: 100_000_000))
            if status != KERN_SUCCESS && status != KERN_OPERATION_TIMED_OUT && status != KERN_ABORTED {
                core.decoder.access { $0.failed = true }
                onFailure(.system(operation: "wait for Dolby data", status: status))
                return
            }
            while let burst = core.bursts.pop(into: payload) {
                let now = DispatchTime.now()
                if now.uptimeNanoseconds - last.uptimeNanoseconds > 250_000_000 { decoder.reset() }
                last = now
                do {
                    let block = try decoder.decode(.init(start: payload, count: burst.size), into: decoded)
                    core.decoder.access {
                        $0 = DecoderState(channels: block.channels, sampleRate: block.sampleRate, failed: false)
                    }
                    _ = llc_ring_write(core.decodedRing, decoded, UInt32(block.frames))
                    failed = false
                } catch {
                    core.decoder.access { $0.failed = true }
                    decoder.reset()
                    // Once per run of bad bursts, not 30 times a second.
                    if !failed {
                        let failure = error as? DolbyDecoder.Failure
                        onFailure(.system(operation: failure?.operation ?? "decode Dolby",
                                          status: failure?.status ?? -1))
                    }
                    failed = true
                }
            }
        }
    }
}
