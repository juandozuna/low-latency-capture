import CaptureContracts
import LLCCore
import Testing
@testable import AudioPipeline

struct EngineTests {
    private func format(_ bitstream: llc_bitstream_kind, source: ActiveSource = .silent,
                        decoder: DecoderState = DecoderState()) -> DetectedAudioFormat {
        let producer = ProducerState(source: source, channels: 6, bitstream: bitstream, hasSignal: true)
        return AudioSession.format(producer: producer, decoder: decoder)
    }

    @Test func reportsWhatArrives() {
        let decoding = DecoderState(channels: 6, sampleRate: 48000, failed: false)
        #expect(format(LLC_BITSTREAM_NONE, source: .pcm) == .pcm(channels: 6))
        #expect(format(LLC_BITSTREAM_NONE) == .none)
        #expect(format(LLC_BITSTREAM_AC3, decoder: decoding) == .dolbyDigital(channels: 6))
        #expect(format(LLC_BITSTREAM_EAC3, decoder: decoding) == .dolbyDigitalPlus(channels: 6))
        #expect(format(LLC_BITSTREAM_DTS) == .unsupported("DTS"))
        #expect(format(LLC_BITSTREAM_TRUEHD) == .unsupported("Dolby TrueHD"))
    }

    @Test func nothingBeforeTheFirstBlock() {
        #expect(AudioSession.format(producer: ProducerState(), decoder: DecoderState()) == .none)
    }

    @Test func settingsAreClampedAndRouted() throws {
        let core = try AudioCore()
        var settings = AudioSettings()
        settings.volume = 2
        settings.offsetMilliseconds = -40
        core.apply(settings, outputChannels: 2, labels: [], stereoPair: (0, 1))
        core.parameters.access {
            #expect($0.volume == 1)
            #expect($0.offsetSeconds == 0)
            #expect($0.generation == 1)
        }
        let surround = core.matrices + AudioCore.matrixIndex(channels: 6) * AudioCore.matrixStride
        #expect(surround[2] == ChannelMap.minus3dB)
    }
}
