import LLCCore
import Testing

private struct Burst: Equatable {
    var kind: UInt32
    var payload: [UInt8]
}

private final class Scanner {
    let raw = llc_iec61937_create()!
    var bursts: [Burst] = []
    deinit { llc_iec61937_destroy(raw) }

    var current: llc_bitstream_kind { llc_iec61937_current(raw) }
    var suspect: Bool { llc_iec61937_suspect(raw) }

    func push(_ words: [UInt16]) {
        let samples = words.map { Int16(bitPattern: $0) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        samples.withUnsafeBufferPointer {
            llc_iec61937_push(raw, $0.baseAddress, $0.count / 2, { context, kind, payload, size in
                let scanner = Unmanaged<Scanner>.fromOpaque(context!).takeUnretainedValue()
                scanner.bursts.append(Burst(kind: kind.rawValue, payload: Array(UnsafeBufferPointer(start: payload, count: size))))
            }, context)
        }
    }

    func silence(frames: Int) { push([UInt16](repeating: 0, count: frames * 2)) }
}

private func words(_ bytes: [UInt8]) -> [UInt16] {
    stride(from: 0, to: bytes.count, by: 2).map {
        UInt16(bytes[$0]) << 8 | ($0 + 1 < bytes.count ? UInt16(bytes[$0 + 1]) : 0)
    }
}

private func payload(sync: [UInt8], count: Int) -> [UInt8] {
    sync + (sync.count..<count).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
}

/// Preamble plus payload, padded to whole frames.
private func burst(type: UInt16, payload: [UInt8], lengthInBytes: Bool = false) -> [UInt16] {
    var out: [UInt16] = [0xf872, 0x4e1f, type, UInt16(lengthInBytes ? payload.count : payload.count * 8)] + words(payload)
    if out.count % 2 != 0 { out.append(0) }
    return out
}

private let ac3 = payload(sync: [0x0b, 0x77], count: 64)

struct IEC61937Tests {
    @Test(arguments: [
        (UInt16(1), [UInt8(0x0b), 0x77], false, LLC_BITSTREAM_AC3.rawValue),
        (21, [0x0b, 0x77], true, LLC_BITSTREAM_EAC3.rawValue),
        (11, [0x7f, 0xfe, 0x80, 0x01], false, LLC_BITSTREAM_DTS.rawValue),
        (12, [0xfe, 0x7f, 0x01, 0x80], false, LLC_BITSTREAM_DTS.rawValue),
        (13, [0x1f, 0xff, 0xe8, 0x00], false, LLC_BITSTREAM_DTS.rawValue),
        (17, [0x01, 0, 0, 0, 0, 0, 0, 0, 0xfe, 0xfe], true, LLC_BITSTREAM_DTS.rawValue),
        (22, [0x07, 0x9e], true, LLC_BITSTREAM_TRUEHD.rawValue),
        (4, [0xff, 0xfb], false, LLC_BITSTREAM_OTHER.rawValue),
    ])
    func deliversPayloadInStreamOrder(type: UInt16, sync: [UInt8], inBytes: Bool, kind: UInt32) {
        let scanner = Scanner()
        let data = payload(sync: sync, count: 101) // odd size
        scanner.push(burst(type: type, payload: data, lengthInBytes: inBytes))
        #expect(scanner.bursts == [Burst(kind: kind, payload: data)])
        #expect(scanner.current.rawValue == kind)
        #expect(scanner.suspect)
    }

    @Test(arguments: [0, 1])
    func survivesASplitAtEveryFrame(lead: Int) {
        // lead = 1 puts the preamble on an odd word.
        var stream = [UInt16](repeating: 0, count: lead) + burst(type: 1, payload: ac3)
        stream += [UInt16](repeating: 0, count: stream.count % 2 + 4)
        for split in stride(from: 0, through: stream.count, by: 2) {
            let scanner = Scanner()
            scanner.push(Array(stream[..<split]))
            scanner.push(Array(stream[split...]))
            #expect(scanner.bursts.map(\.payload) == [ac3], "split at word \(split)")
        }
        let scanner = Scanner()
        for frame in stride(from: 0, to: stream.count, by: 2) { scanner.push(Array(stream[frame..<frame + 2])) }
        #expect(scanner.bursts.map(\.payload) == [ac3])
    }

    @Test func resynchronisesAfterGarbageAndBrokenBursts() {
        let scanner = Scanner()
        var stream: [UInt16] = [1, 2, 0xf872, 0xf872, 0x4e1f, 1, 0xffff, 3] // length far too large
        stream += [0xf872, 0x4e1f, 1, 512, 0x1234, 0x5678]                   // wrong elementary sync
        stream += [0xf872, 0x4e1f, 1 | 0x80, 512, 0x0b77, 0]                 // marked damaged
        stream += [0xf872, 0]
        scanner.push(stream)
        #expect(scanner.bursts.isEmpty)
        #expect(scanner.current == LLC_BITSTREAM_NONE)
        #expect(scanner.suspect)
        scanner.push(burst(type: 1, payload: ac3))
        #expect(scanner.bursts.map(\.payload) == [ac3])
    }

    @Test func suspectsFromTheFirstSyncWordBeforeABurstIsComplete() {
        let scanner = Scanner()
        #expect(!scanner.suspect)
        scanner.push([0xf872, 0x4e1f])
        #expect(scanner.suspect)
        #expect(scanner.current == LLC_BITSTREAM_NONE)
        scanner.silence(frames: 12_000)
        #expect(!scanner.suspect)
    }

    @Test func expiresAfterAQuarterSecondWithoutBursts() {
        let scanner = Scanner()
        scanner.push(burst(type: 1, payload: ac3))
        scanner.silence(frames: 11_000)
        #expect(scanner.current == LLC_BITSTREAM_AC3)
        scanner.push([0xf872, 0x4e1f, 3, 32, 0, 0]) // a pause burst keeps it alive
        scanner.silence(frames: 11_000)
        #expect(scanner.current == LLC_BITSTREAM_AC3)
        scanner.silence(frames: 2_000)
        #expect(scanner.current == LLC_BITSTREAM_NONE)
        #expect(!scanner.suspect)
    }

    @Test func holdsOnThroughABurstLongerThanTheTimeout() {
        let scanner = Scanner()
        let mat = payload(sync: [0x07, 0x9e], count: 61424)
        scanner.push(burst(type: 22, payload: mat, lengthInBytes: true))
        #expect(scanner.bursts.map(\.payload) == [mat])
        #expect(scanner.current == LLC_BITSTREAM_TRUEHD)
    }

    @Test func resetForgetsEverything() {
        let scanner = Scanner()
        let stream = burst(type: 1, payload: ac3)
        scanner.push(Array(stream[..<10]))
        llc_iec61937_reset(scanner.raw)
        #expect(!scanner.suspect)
        scanner.push(Array(stream[10...]))
        #expect(scanner.bursts.isEmpty)
    }

    @Test func randomPCMIsNeverABitstream() {
        var random = SeededGenerator(seed: 42)
        let scanner = Scanner()
        for _ in 0..<200 {
            var block = (0..<4096).map { _ in UInt16.random(in: 0...0xffff, using: &random) }
            // Force sync words in, followed by random Pc, Pd and payload.
            for at in stride(from: 0, to: 4000, by: 500) { block[at] = 0xf872; block[at + 1] = 0x4e1f }
            scanner.push(block)
        }
        #expect(scanner.bursts.isEmpty)
        #expect(scanner.current == LLC_BITSTREAM_NONE)
    }

    @Test func toleratesMissingArguments() {
        llc_iec61937_push(nil, nil, 0, nil, nil)
        llc_iec61937_reset(nil)
        llc_iec61937_destroy(nil)
        #expect(llc_iec61937_current(nil) == LLC_BITSTREAM_NONE)
        #expect(!llc_iec61937_suspect(nil))
        let scanner = Scanner()
        let samples = burst(type: 1, payload: ac3).map { Int16(bitPattern: $0) }
        llc_iec61937_push(scanner.raw, samples, samples.count / 2, nil, nil) // no callback
        #expect(scanner.current == LLC_BITSTREAM_AC3)
    }
}
