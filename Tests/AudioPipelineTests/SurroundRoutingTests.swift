import CaptureContracts
import CoreAudio
import CoreAudioTypes
import LLCCore
import Testing
@testable import AudioPipeline

private let L = kAudioChannelLabel_Left, R = kAudioChannelLabel_Right, C = kAudioChannelLabel_Center
private let LFE = kAudioChannelLabel_LFEScreen
private let Ls = kAudioChannelLabel_LeftSurround, Rs = kAudioChannelLabel_RightSurround
private let Lrs = kAudioChannelLabel_RearSurroundLeft, Rrs = kAudioChannelLabel_RearSurroundRight

/// WAVE slot order.
private let slots: [AudioChannelLabel] = [L, R, C, LFE, Ls, Rs, Lrs, Rrs]

/// What each device channel plays, as the output callback produces it, when slot n carries (n + 1) / 16.
private func play(source: Int, device: [AudioChannelLabel]) throws -> [Float] {
    let core = try AudioCore()
    let renderer = Renderer(core: core, outputRate: 48000)
    core.apply(AudioSettings(), outputChannels: device.count, labels: device, stereoPair: (0, 1))
    core.producer.access {
        $0 = ProducerState(source: .pcm, channels: source, sampleRate: 48000, chunk: 512, hasSignal: true)
    }
    let input = (0..<512 * 8).map { $0 % 8 < source ? Float($0 % 8 + 1) / 16 : 0 }
    var data = [Float](repeating: 0, count: 512 * device.count)
    for _ in 0..<8 {
        _ = llc_ring_write(core.pcmRing, input, 512)
        data.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(device.count), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            withUnsafeMutablePointer(to: &list) { renderer.render(UnsafeMutableAudioBufferListPointer($0)) }
        }
    }
    return Array(data.suffix(device.count))
}

private func close(_ a: [Float], _ b: [Float]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-4 }
}

struct SurroundRoutingTests {
    /// Rears before sides, centre first: nothing matches WAVE order by index.
    private static let shuffled71: [AudioChannelLabel] = [C, L, R, Lrs, Rrs, Ls, Rs, LFE]

    @Test(arguments: [slots, shuffled71])
    func sevenOneFollowsTheDeviceLabels(device: [AudioChannelLabel]) throws {
        let matrix = ChannelMap.outputMatrix(source: 8, outputs: 8, labels: device, stereoPair: (0, 1), mode: .auto)
        for output in 0..<8 {
            for slot in 0..<8 { #expect(matrix[output, slot] == (device[output] == slots[slot] ? 1 : 0)) }
        }
        // A level this low stays below the limiter.
        let expected = device.map { Float(slots.firstIndex(of: $0)! + 1) / 16 }
        #expect(close(try play(source: 8, device: device), expected))
    }

    @Test(arguments: [[L, R, C, LFE, Ls, Rs], [L, R, Ls, Rs, C, LFE], [L, R, C, LFE, Lrs, Rrs]])
    func sevenOneFoldsTheRearPairIntoFiveOne(device: [AudioChannelLabel]) throws {
        let k = ChannelMap.minus3dB
        let surroundLeft = device.firstIndex(of: Ls) ?? device.firstIndex(of: Lrs)!
        let surroundRight = device.firstIndex(of: Rs) ?? device.firstIndex(of: Rrs)!
        var wanted = [[Float]](repeating: [Float](repeating: 0, count: 8), count: 6)
        for (slot, label) in [L, R, C, LFE].enumerated() { wanted[device.firstIndex(of: label)!][slot] = 1 }
        wanted[surroundLeft][4] = 1
        wanted[surroundLeft][6] = k
        wanted[surroundRight][5] = 1
        wanted[surroundRight][7] = k
        let matrix = ChannelMap.outputMatrix(source: 8, outputs: 6, labels: device, stereoPair: (0, 1), mode: .auto)
        for output in 0..<6 {
            #expect((0..<8).map { matrix[output, $0] } == wanted[output], "output \(output)")
        }
        // The limiter may act on the summed surrounds, so levels are compared as a ratio to the left channel.
        let out = try play(source: 8, device: device)
        let left = out[device.firstIndex(of: L)!]
        let expected = wanted.map { row in (0..<8).reduce(Float(0)) { $0 + row[$1] * Float($1 + 1) / 16 } }
        let scale = left / expected[device.firstIndex(of: L)!]
        #expect(scale > 0.5)
        #expect(close(out, expected.map { $0 * scale }))
    }

    @Test(arguments: [slots, shuffled71])
    func fiveOneLeavesTheRearsSilent(device: [AudioChannelLabel]) throws {
        let out = try play(source: 6, device: device)
        for (output, label) in device.enumerated() {
            let slot = slots.firstIndex(of: label)!
            if slot >= 6 {
                #expect(out[output] == 0)
            } else {
                #expect(abs(out[output] - Float(slot + 1) / 16) < 1e-4)
            }
        }
    }
}
