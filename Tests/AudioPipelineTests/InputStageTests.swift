import CoreAudio
import Foundation
import LLCCore
import Testing
@testable import AudioPipeline

private let ac3: [Int16] = {
    let bytes = [UInt8](Data(base64Encoded: ac3SpdifFixtureBase64, options: .ignoreUnknownCharacters)!)
    return stride(from: 0, to: bytes.count, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
}()

/// What the HAL hands over for these Int16 words.
private func floats(_ words: [Int16]) -> [Float] { words.map { Float($0) / 32768 } }

private func tone(frames: Int) -> [Float] {
    (0..<frames).flatMap { n in
        let x = Float(0.25 * sin(2 * .pi * 440 * Double(n) / 48000))
        return [x, -x]
    }
}

/// One IEC 61937 burst of `period` stereo frames whose payload starts with `sync`.
private func burst(type: UInt16, sync: [UInt8], payloadBytes: Int, lengthInBytes: Bool, period: Int) -> [Int16] {
    var words: [UInt16] = [0xf872, 0x4e1f, type, UInt16(lengthInBytes ? payloadBytes : payloadBytes * 8)]
    var payload = sync + (sync.count..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
    if payload.count % 2 == 1 { payload.append(0) }
    words += stride(from: 0, to: payload.count, by: 2).map { UInt16(payload[$0]) << 8 | UInt16(payload[$0 + 1]) }
    words += [UInt16](repeating: 0, count: period * 2 - words.count)
    return words.map { Int16(bitPattern: $0) }
}

private final class Harness {
    let core: AudioCore
    let stage: InputStage

    init(rate: Double = 48000) throws {
        core = try AudioCore()
        stage = InputStage(core: core, sampleRate: rate)!
    }

    var producer: ProducerState { core.producer.access { $0 } }
    var ringFill: Int { Int(llc_ring_fill(core.pcmRing)) }

    /// Feeds one block of interleaved stereo.
    func feed(_ samples: [Float]) {
        var data = samples
        data.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            withUnsafeMutablePointer(to: &list) { stage.process(UnsafeMutableAudioBufferListPointer($0)) }
        }
    }

    /// Takes everything out of the PCM ring, 8 slots per frame.
    func drain() -> [Float] {
        var out = [Float](repeating: -9, count: ringFill * 8)
        let read = out.withUnsafeMutableBufferPointer {
            llc_ring_read(core.pcmRing, $0.baseAddress!, UInt32($0.count / 8))
        }
        return Array(out.prefix(Int(read) * 8))
    }
}

/// Feeds `samples` in 512-frame blocks, returning what was seen after each.
private func run(_ harness: Harness, _ samples: [Float], _ after: (Int) -> Void) {
    var frame = 0
    while (frame + 512) * 2 <= samples.count {
        harness.feed(Array(samples[frame * 2..<(frame + 512) * 2]))
        frame += 512
        after(frame)
    }
}

struct InputStageTests {
    /// Starting mid-burst checks that payload heard before the first preamble is not played.
    @Test(arguments: [0, 1, 300, 700, 1000, 1535])
    func ac3IsNeverPlayedAsPCM(startFrame: Int) throws {
        let harness = try Harness()
        let stream = Array(floats(Array(repeating: ac3, count: 16).flatMap { $0 }).dropFirst(startFrame * 2))
        var written = 0, pcmReports = 0, decodedReports = 0
        run(harness, stream) { _ in
            written = max(written, harness.ringFill)
            if harness.producer.source == .pcm { pcmReports += 1 }
            if harness.producer.source == .decoded { decodedReports += 1 }
        }
        #expect(written == 0)
        #expect(pcmReports == 0)
        #expect(decodedReports > 100)
        #expect(harness.producer.bitstream == LLC_BITSTREAM_AC3)
    }

    @Test(arguments: [(11, 512), (12, 1024), (13, 2048)])
    func dtsIsNeverPlayed(type: Int, period: Int) throws {
        let harness = try Harness()
        let one = burst(type: UInt16(type), sync: [0x7f, 0xfe, 0x80, 0x01], payloadBytes: period * 2,
                        lengthInBytes: false, period: period)
        let stream = floats(Array(repeating: one, count: 4 * 48000 / period).flatMap { $0 })
        var written = 0, pcmReports = 0
        run(harness, stream) { _ in
            written = max(written, harness.ringFill)
            if harness.producer.source == .pcm { pcmReports += 1 }
        }
        #expect(written == 0)
        #expect(pcmReports == 0)
        #expect(AudioSession.format(producer: harness.producer, decoder: DecoderState()) == .unsupported("DTS"))
    }

    @Test func trueHDIsNeverPlayed() throws {
        let harness = try Harness(rate: 192000)
        let one = burst(type: 22, sync: [0x07, 0x9e], payloadBytes: 61424, lengthInBytes: true, period: 15360)
        let stream = floats(Array(repeating: one, count: 50).flatMap { $0 }) // 4 s at 192 kHz
        var written = 0, pcmReports = 0
        run(harness, stream) { _ in
            written = max(written, harness.ringFill)
            if harness.producer.source == .pcm { pcmReports += 1 }
        }
        #expect(written == 0)
        #expect(pcmReports == 0)
        #expect(AudioSession.format(producer: harness.producer, decoder: DecoderState()) == .unsupported("Dolby TrueHD"))
    }

    @Test func pcmStartsAfterTheHoldOff() throws {
        let harness = try Harness()
        let input = tone(frames: 512 * 12)
        var fills: [Int] = []
        run(harness, input) { _ in fills.append(harness.ringFill) }
        let quietBlocks = InputStage.holdoffFrames / 512 - 1
        #expect(fills.prefix(quietBlocks).allSatisfy { $0 == 0 })
        #expect(fills[quietBlocks] == 512)
        #expect(fills.last == (12 - quietBlocks) * 512)
        #expect(harness.producer.source == .pcm)
        let first = harness.drain()
        let offset = quietBlocks * 512
        #expect((0..<512).allSatisfy {
            first[$0 * 8] == input[(offset + $0) * 2] && first[$0 * 8 + 1] == input[(offset + $0) * 2 + 1]
                && first[$0 * 8 + 2] == 0
        })
    }

    @Test func pcmReturnsOnlyAfterTheHoldOff() throws {
        let harness = try Harness()
        // The last burst ends one period before the fixture does, plus its own preamble and payload.
        let payloadBytes = (Int(UInt16(bitPattern: ac3[3 * 1536 * 2 + 3])) + 7) / 8
        let lastBurstEnd = 3 * 1536 + 4 + payloadBytes / 4
        let stream = floats(ac3) + tone(frames: 48000)
        var firstWrite: Int?
        run(harness, stream) { frame in
            if firstWrite == nil, harness.ringFill > 0 { firstWrite = frame }
        }
        // 250 ms until the scanner gives the bitstream up, then the hold-off.
        let earliest = lastBurstEnd + 12000 + InputStage.holdoffFrames - 512
        let written = try #require(firstWrite)
        #expect(written >= earliest)
        #expect(written <= earliest + 1536)
        #expect(harness.producer.source == .pcm)
    }

    @Test(arguments: [(1, 2), (2, 2), (6, 6), (8, 8)])
    func networkChannelsLandInTheirSlots(channels: Int, layout: Int) throws {
        let harness = try Harness(rate: 0)
        let frames = InputStage.maxFrames + 100
        let samples = (0..<frames * channels).map { Float($0 % channels + 1) / 10 }
        samples.withUnsafeBufferPointer {
            harness.stage.receive(samples: $0.baseAddress!, frames: frames, channels: channels, sampleRate: 48000)
        }
        let expected: [Float] = (0..<8).map { slot in
            if channels == 1 { return slot < 2 ? 0.1 : 0 }
            return slot < channels ? Float(slot + 1) / 10 : 0
        }
        let out = harness.drain()
        #expect(out.count == frames * 8)
        #expect(stride(from: 0, to: out.count, by: 8).allSatisfy { Array(out[$0..<$0 + 8]) == expected })
        #expect(harness.producer.source == .pcm)
        #expect(harness.producer.channels == layout)
        #expect(harness.producer.sampleRate == 48000)
    }
}
