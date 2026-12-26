import CaptureContracts
import CoreAudioTypes
import Testing
@testable import AudioPipeline

private let surround71: [AudioChannelLabel] = [
    kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center, kAudioChannelLabel_LFEScreen,
    kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
    kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
]

struct ChannelMapTests {
    @Test func stereoDownmixUsesBS775AndDropsLFE() {
        let m = ChannelMap.outputMatrix(source: 8, outputs: 2, labels: [], stereoPair: (0, 1), mode: .auto)
        let k = ChannelMap.minus3dB
        #expect((0..<8).map { m[0, $0] } == [1, 0, k, 0, k, 0, k, 0])
        #expect((0..<8).map { m[1, $0] } == [0, 1, k, 0, 0, k, 0, k])
    }

    @Test func multichannelGoesStraightWhenLayoutAllows() {
        let m = ChannelMap.outputMatrix(source: 6, outputs: 8, labels: surround71, stereoPair: (0, 1), mode: .auto)
        for output in 0..<8 {
            for slot in 0..<8 { #expect(m[output, slot] == (output == slot && slot < 6 ? 1 : 0)) }
        }
    }

    @Test func unlabelledMultichannelDeviceIsDownmixed() {
        let m = ChannelMap.outputMatrix(source: 6, outputs: 8, labels: Array(repeating: 0, count: 8),
                                        stereoPair: (2, 3), mode: .auto)
        #expect(m[2, 0] == 1)
        #expect(m[3, 1] == 1)
        #expect(m[0, 0] == 0)
    }

    @Test func stereoModeForcesDownmix() {
        let m = ChannelMap.outputMatrix(source: 6, outputs: 8, labels: surround71, stereoPair: (0, 1), mode: .stereo)
        #expect(m[0, 2] == ChannelMap.minus3dB)
        #expect(m[2, 2] == 0)
    }

    @Test func offModeDropsMissingChannels() {
        let m = ChannelMap.outputMatrix(source: 6, outputs: 2, labels: [], stereoPair: (0, 1), mode: .off)
        #expect(m[0, 0] == 1)
        #expect(m[1, 1] == 1)
        #expect((2..<8).allSatisfy { m[0, $0] == 0 && m[1, $0] == 0 })
    }

    @Test func monoOutputAveragesBothSides() {
        let m = ChannelMap.outputMatrix(source: 2, outputs: 1, labels: [], stereoPair: (0, 0), mode: .auto)
        #expect(m[0, 0] == 0.5)
        #expect(m[0, 1] == 0.5)
    }

    @Test func ac3DecoderOrderBecomesWave() {
        // Apple's AC-3 decoder order for 3/2+LFE: L C R Ls Rs LFE.
        let m = ChannelMap.waveMatrix(labels: [1, 3, 2, 5, 6, 4])
        let expected = [0, 2, 1, 4, 5, 3]
        for (input, slot) in expected.enumerated() { #expect(m[slot, input] == 1) }
        #expect(ChannelMap.layoutChannels(of: m) == 6)
    }

    @Test func rearOnlySurroundsLandOnSurroundSlots() {
        let m = ChannelMap.waveMatrix(labels: [1, 2, kAudioChannelLabel_RearSurroundLeft,
                                               kAudioChannelLabel_RearSurroundRight])
        #expect(m[4, 2] == 1)
        #expect(m[5, 3] == 1)
    }

    @Test func layoutSizes() {
        #expect([1, 2, 4, 6, 7, 8, 16].map(ChannelMap.layoutChannels) == [2, 2, 2, 6, 6, 8, 8])
    }
}
