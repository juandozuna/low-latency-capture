import Foundation
import LLCCore
import Testing
@testable import AudioPipeline

private let fixture = [UInt8](Data(base64Encoded: ac3SpdifFixtureBase64, options: .ignoreUnknownCharacters)!)

/// The AC-3 frames of the fixture, cut out of their IEC 61937 bursts without the core.
private func burstPayloads() -> [[UInt8]] {
    stride(from: 0, to: fixture.count, by: 6144).map { start in
        let size = (Int(fixture[start + 6]) | Int(fixture[start + 7]) << 8) / 8
        return stride(from: start + 8, to: start + 8 + size, by: 2).flatMap { [fixture[$0 + 1], fixture[$0]] }
    }
}

private func goertzel(_ samples: [Float], _ frequency: Double) -> Double {
    var s = 0.0, c = 0.0
    for (i, x) in samples.enumerated() {
        let phase = 2 * .pi * frequency * Double(i) / 48000
        s += Double(x) * sin(phase)
        c += Double(x) * cos(phase)
    }
    return (s * s + c * c).squareRoot() * 2 / Double(samples.count)
}

struct BitstreamTests {
    @Test func syncFrameHeader() {
        let frame = burstPayloads()[0].withUnsafeBufferPointer(SyncFrame.parse)
        #expect(frame == SyncFrame(isEnhanced: false, sampleRate: 48000, channels: 6))
    }

    @Test func decodesToWaveOrder() throws {
        let decoder = DolbyDecoder()
        let block = UnsafeMutablePointer<Float>.allocate(capacity: DolbyDecoder.maxFrames * 8)
        defer { block.deallocate() }
        var samples: [Float] = []
        for var payload in burstPayloads() {
            let decoded = try payload.withUnsafeMutableBufferPointer { try decoder.decode($0, into: block) }
            #expect(decoded.channels == 6)
            #expect(decoded.sampleRate == 48000)
            samples += UnsafeBufferPointer(start: block, count: decoded.frames * 8)
        }
        let tail = samples.count / 8 - 2400
        let tones: [Double] = [300, 500, 700, 60, 1100, 1300]
        for (slot, tone) in tones.enumerated() {
            let channel = (tail..<tail + 2400).map { samples[$0 * 8 + slot] }
            #expect(abs(goertzel(channel, tone) - 0.5) < 0.05, "slot \(slot)")
        }
        #expect(stride(from: 6, to: samples.count, by: 8).allSatisfy { samples[$0] == 0 })
    }

    /// Int16 through Float32 and back still carries bursts the scanner recognises.
    @Test func floatRoundTripKeepsTheBitstream() throws {
        let scanner = try #require(llc_iec61937_create())
        defer { llc_iec61937_destroy(scanner) }
        let pcm = stride(from: 0, to: fixture.count, by: 2).map { i -> Int16 in
            let original = Int16(bitPattern: UInt16(fixture[i]) | UInt16(fixture[i + 1]) << 8)
            return SampleConversion.int16(Float(original) / 32768)
        }
        var found = 0
        withUnsafeMutablePointer(to: &found) { count in
            llc_iec61937_push(scanner, pcm, pcm.count / 2, { context, kind, _, _ in
                if kind == LLC_BITSTREAM_AC3 { context!.assumingMemoryBound(to: Int.self).pointee += 1 }
            }, count)
        }
        #expect(found >= 3)
        #expect(llc_iec61937_suspect(scanner))
    }

    @Test func burstPipeKeepsWholeBursts() throws {
        let pipe = try #require(BurstPipe())
        let payload = burstPayloads()[0]
        #expect(pipe.push(kind: 1, payload: payload, size: payload.count))
        var out = [UInt8](repeating: 0, count: BurstPipe.maxPayload)
        let burst = try #require(out.withUnsafeMutableBufferPointer { pipe.pop(into: $0.baseAddress!) })
        #expect(burst.kind == 1)
        #expect(Array(out.prefix(burst.size)) == payload)
    }
}
