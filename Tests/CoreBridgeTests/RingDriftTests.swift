import LLCCore
import Testing

struct RingTests {
    @Test func rejectsImpossibleShapes() {
        #expect(llc_ring_create(0, 16) == nil)
        #expect(llc_ring_create(2, 0) == nil)
        #expect(llc_ring_create(1000, 16) == nil)
        #expect(llc_ring_create(2, .max) == nil)
        llc_ring_destroy(nil)
    }

    @Test func keepsOrderAcrossWraparound() {
        let ring = llc_ring_create(3, 7)!
        defer { llc_ring_destroy(ring) }
        var next: Float = 0, expected: Float = 0
        for round in 0..<200 {
            let want = UInt32(round % 6 + 1)
            let room = 7 - llc_ring_fill(ring)
            let input = (0..<Int(want) * 3).map { next + Float($0) }
            let wrote = llc_ring_write(ring, input, want)
            #expect(wrote == min(want, room))
            next += Float(wrote * 3)

            var output = [Float](repeating: -1, count: 15)
            let read = llc_ring_read(ring, &output, UInt32(round % 5))
            for value in output.prefix(Int(read) * 3) {
                #expect(value == expected)
                expected += 1
            }
        }
        #expect(expected > 500)
    }

    @Test func fillsDropsAndUnderruns() {
        let ring = llc_ring_create(1, 8)!
        defer { llc_ring_destroy(ring) }
        var output = [Float](repeating: 0, count: 16)
        #expect(llc_ring_read(ring, &output, 4) == 0)
        #expect(llc_ring_write(ring, (0..<16).map(Float.init), 16) == 8)
        #expect(llc_ring_fill(ring) == 8)
        llc_ring_drop(ring, 5)
        #expect(llc_ring_fill(ring) == 3)
        #expect(llc_ring_read(ring, &output, 16) == 3)
        #expect(output.prefix(3) == [5, 6, 7])
        llc_ring_drop(ring, 100)
        #expect(llc_ring_fill(ring) == 0)
    }

    @Test func passesEveryFrameBetweenTwoThreads() async {
        nonisolated(unsafe) let ring = llc_ring_create(2, 64)!
        defer { llc_ring_destroy(ring) }
        let total = 20_000
        let producer = Task.detached {
            var next = 0
            while next < total {
                let count = min(17, total - next)
                let block = (0..<count).flatMap { [Float(next + $0), -Float(next + $0)] }
                next += Int(llc_ring_write(ring, block, UInt32(count)))
                await Task.yield()
            }
        }
        var seen = 0, wrong = 0
        var output = [Float](repeating: 0, count: 46)
        while seen < total {
            let read = Int(llc_ring_read(ring, &output, 23))
            for frame in 0..<read where output[frame * 2] != Float(seen + frame) || output[frame * 2 + 1] != -Float(seen + frame) {
                wrong += 1
            }
            seen += read
            await Task.yield()
        }
        await producer.value
        #expect(wrong == 0)
    }
}

struct DriftTests {
    @Test(arguments: [200.0, -200.0, 0.0])
    func holdsTargetAgainstClockDrift(ppm: Double) {
        var drift = llc_drift()
        llc_drift_init(&drift, 1000)
        let step = 0.01, rate = 48_000.0
        var fill = 1000.0, previous = 1.0, worstStep = 0.0, worstFill = 0.0
        for i in 0..<30_000 {
            let ratio = llc_drift_update(&drift, fill, step)
            worstStep = max(worstStep, abs(ratio - previous))
            previous = ratio
            fill += rate * step * ((1 + ppm / 1e6) - ratio)
            if i > 100 { worstFill = max(worstFill, abs(fill - 1000)) }
        }
        #expect(abs(drift.ratio - (1 + ppm / 1e6)) < 5e-6)
        #expect(abs(fill - 1000) < 2)
        #expect(worstFill < 40)
        #expect(worstStep <= 0.004 * step + 1e-12)
    }

    @Test func recoversFromALargeErrorWithoutJumpsOrRunaway() {
        var drift = llc_drift()
        llc_drift_init(&drift, 500)
        var fill = 500.0
        _ = llc_drift_update(&drift, fill, 0.01)
        fill = 2500
        var previous = drift.ratio
        for _ in 0..<60_000 {
            let ratio = llc_drift_update(&drift, fill, 0.01)
            #expect(ratio >= 0.995 && ratio <= 1.005)
            #expect(abs(ratio - previous) <= 0.004 * 0.01 + 1e-12)
            previous = ratio
            fill += 480 * (1 - ratio)
        }
        #expect(abs(fill - 500) < 5)
    }

    @Test func ignoresNonsense() {
        var drift = llc_drift()
        llc_drift_init(&drift, 500)
        #expect(!drift.primed && drift.ratio == 1)
        #expect(llc_drift_update(&drift, .nan, 0.01) == 1)
        #expect(llc_drift_update(&drift, 900, 0) == 1)
        #expect(llc_drift_update(&drift, 900, -1) == 1)
        #expect(!drift.primed)
        llc_drift_init(nil, 1)
        #expect(llc_drift_update(nil, 1, 1) == 1)
    }
}
