import CaptureContracts
import Foundation
import LLCCore
import Testing
@testable import CoreBridge

let codec = CoreEDIDCodec()

let allChoices: [EDIDChoice] = EDIDPreset.allCases.flatMap { preset in
    EDIDAudioCapability.allCases.map { EDIDChoice(preset: preset, audio: $0) }
}

func built(_ preset: EDIDPreset = .p1080at60, _ audio: EDIDAudioCapability = .stereo) throws -> Data {
    try codec.build(EDIDChoice(preset: preset, audio: audio), name: "Test Card")
}

func fixingChecksums(_ data: Data) -> Data {
    var bytes = [UInt8](data)
    _ = bytes.withUnsafeMutableBufferPointer { llc_edid_fix_checksums($0.baseAddress, $0.count) }
    return Data(bytes)
}

func parse(_ data: Data) -> (llc_status, llc_edid_info) {
    var info = llc_edid_info()
    let status = [UInt8](data).withUnsafeBufferPointer { llc_edid_parse($0.baseAddress, $0.count, &info) }
    return (status, info)
}

/// A base block plus one CTA extension holding the given data block bytes.
func edid(dataBlocks: [UInt8]) throws -> Data {
    var bytes = [UInt8](try built())
    bytes.replaceSubrange(128..<256, with: [UInt8](repeating: 0, count: 128))
    bytes[128] = 2
    bytes[129] = 3
    bytes[130] = UInt8(4 + dataBlocks.count)
    bytes.replaceSubrange(132..<132 + dataBlocks.count, with: dataBlocks)
    return fixingChecksums(Data(bytes))
}

private func contains(_ data: Data, _ pattern: [UInt8]) -> Bool { data.range(of: Data(pattern)) != nil }

struct EDIDBuildTests {
    @Test(arguments: allChoices)
    func buildsValidEDIDThatReadsBack(choice: EDIDChoice) throws {
        let data = try codec.build(choice, name: "Test Card")
        #expect(data.count == 256)
        let summary = codec.summarize(data)
        #expect(summary.issues.isEmpty)
        #expect(summary.isWritable)
        #expect(summary.name == "Test Card")
        #expect(summary.manufacturer == "LLC")

        let preferred = switch choice.preset {
        case .p1080at60: "1920 x 1080 at 60 Hz"
        case .p1080at120: "1920 x 1080 at 120 Hz"
        case .p1440at60: "2560 x 1440 at 60 Hz"
        case .p2160at60: "3840 x 2160 at 60 Hz"
        }
        #expect(summary.modes.first == preferred)
        #expect(summary.modes.contains("1280 x 720 at 60 Hz"))
        #expect(summary.modes.contains("640 x 480 at 60 Hz"))

        let audio = switch choice.audio {
        case .stereo: ["PCM, 2 channels, up to 48 kHz"]
        case .pcm51: ["PCM, 6 channels, up to 48 kHz"]
        case .pcm71: ["PCM, 8 channels, up to 48 kHz"]
        case .dolbyDigital: ["PCM, 2 channels, up to 48 kHz", "Dolby Digital, 6 channels, up to 48 kHz"]
        }
        #expect(summary.audio == audio)

        let speakers: UInt8 = switch choice.audio {
        case .stereo: 0x01
        case .pcm51, .dolbyDigital: 0x0f
        case .pcm71: 0x4f
        }
        let (status, info) = parse(data)
        #expect(status == LLC_OK)
        #expect(info.speaker_allocation == speakers)
        #expect(info.has_hdmi_vsdb)
        #expect(!info.supports_hdr10)
        #expect(info.block_count == 2)
    }

    /// Without these flags edid-decode rejects the EDID and sources may crop the picture or guess the colour range.
    @Test(arguments: EDIDPreset.allCases)
    func declaresRangeAndUnderscan(preset: EDIDPreset) throws {
        let data = try built(preset)
        #expect(data[24] & 0x04 != 0)
        #expect(data[131] & 0x80 != 0)
        #expect(contains(data, [0xe2, 0x00, 0x4a]))
    }

    @Test func uses4K60Signalling() throws {
        let data = try built(.p2160at60)
        // HF-VSDB, version 1, 600 MHz, SCDC present.
        #expect(contains(data, [0x67, 0xd8, 0x5d, 0xc4, 0x01, 120, 0x80, 0x00]))
        // HDMI VSDB stays at its 340 MHz ceiling.
        #expect(contains(data, [0x67, 0x03, 0x0c, 0x00, 0x10, 0x00, 0x00, 68]))
        // CTA-861 VIC 97 timing: 594 MHz, 3840 + 560 by 2160 + 90.
        #expect(Array(data[54..<62]) == [0x08, 0xe8, 0x00, 0x30, 0xf2, 0x70, 0x5a, 0x80])
    }

    @Test(arguments: [EDIDPreset.p1080at60, .p1080at120, .p1440at60])
    func omitsForumBlockBelow340MHz(preset: EDIDPreset) throws {
        #expect(!contains(try built(preset), [0xd8, 0x5d, 0xc4]))
    }

    @Test func uses1080p60ReferenceTiming() throws {
        let data = try built()
        #expect(Array(data[54..<66]) == [0x02, 0x3a, 0x80, 0x18, 0x71, 0x38, 0x2d, 0x40, 0x58, 0x2c, 0x45, 0x00])
    }

    @Test func truncatesAndCleansNames() throws {
        let data = try codec.build(EDIDChoice(), name: "Pokémon Capture Deluxe")
        #expect(codec.summarize(data).name == "Pokemon Captu")
        #expect(codec.summarize(try codec.build(EDIDChoice(), name: "")).name == "Capture")
    }

    @Test func refusesBadSpecs() {
        var spec = llc_edid_spec()
        var out = [UInt8](repeating: 0, count: 256)
        var size = 0
        func build(capacity: Int = 256) -> llc_status {
            out.withUnsafeMutableBufferPointer { llc_edid_build(&spec, $0.baseAddress, capacity, &size) }
        }
        #expect(build() == LLC_ERR_INVALID_ARGUMENT) // no mode
        spec.mode_count = 1
        #expect(build() == LLC_ERR_UNSUPPORTED) // unknown timing
        #expect(build(capacity: 255) == LLC_ERR_BUFFER_TOO_SMALL)
        spec.mode_count = Int(LLC_EDID_MAX_MODES) + 1
        #expect(build() == LLC_ERR_INVALID_ARGUMENT)
        spec.mode_count = 1
        spec.audio_count = 1 // zeroed descriptor
        #expect(build() == LLC_ERR_INVALID_ARGUMENT)
        #expect(llc_edid_build(nil, nil, 0, nil) == LLC_ERR_INVALID_ARGUMENT)
    }

    @Test func diffListsOnlyChangedBytes() {
        let changes = codec.diff(Data([1, 2, 3]), Data([1, 9, 3, 4]))
        #expect(changes == [ByteChange(offset: 1, before: 2, after: 9), ByteChange(offset: 3, before: nil, after: 4)])
        #expect(codec.diff(Data([1]), Data()) == [ByteChange(offset: 0, before: 1, after: nil)])
    }

    @Test func fixesChecksumsAndRefusesOddSizes() throws {
        var bytes = [UInt8](try built())
        bytes[127] &+= 1
        bytes[255] &+= 1
        #expect(codec.summarize(Data(bytes)).issues.map(\.offset) == [127, 255])
        #expect(codec.summarize(fixingChecksums(Data(bytes))).issues.isEmpty)
        #expect(bytes.withUnsafeMutableBufferPointer { llc_edid_fix_checksums($0.baseAddress, 100) } == LLC_ERR_INVALID_ARGUMENT)
        #expect(llc_edid_fix_checksums(nil, 128) == LLC_ERR_INVALID_ARGUMENT)
    }
}

struct EDIDParseTests {
    @Test func readsVideoAudioSpeakerVendorAndHDRBlocks() throws {
        let data = try edid(dataBlocks: [
            0x43, 0x90, 0x60, 0xc0, // VIC 16 native, VIC 96, byte 192 = native VIC 64
            0x23, 0x0f, 0x7f, 0x07, // LPCM 8 channels up to 192 kHz
            0x83, 0x4f, 0x00, 0x00,
            0x65, 0x03, 0x0c, 0x00, 0x10, 0x00,
            0xe3, 0x06, 0x05, 0x01, // HDR static metadata with SMPTE ST 2084
        ])
        let summary = codec.summarize(data)
        #expect(summary.issues.isEmpty)
        #expect(summary.supportsHDR10)
        #expect(summary.modes.contains("3840 x 2160 at 50 Hz"))
        #expect(summary.modes.contains("1920 x 1080 at 100 Hz"))
        #expect(summary.audio == ["PCM, 8 channels, up to 192 kHz"])
        let (_, info) = parse(data)
        #expect(info.has_hdmi_vsdb)
        #expect(info.speaker_allocation == 0x4f)
    }

    @Test func readsStandardAndEstablishedTimings() throws {
        var bytes = [UInt8](try built())
        bytes[36] = 0x08 // 1024x768 at 60
        bytes[40] = 0x81
        bytes[41] = 0x80 // 1280x1024 at 60
        let summary = codec.summarize(fixingChecksums(Data(bytes)))
        #expect(summary.modes.contains("1024 x 768 at 60 Hz"))
        #expect(summary.modes.contains("1280 x 1024 at 60 Hz"))
    }

    @Test func truncatedAndEmptyInputIsReported() throws {
        let data = try built()
        for length in 0..<data.count {
            let summary = codec.summarize(data.prefix(length))
            #expect(!summary.isWritable, "length \(length)")
        }
        #expect(parse(data.prefix(127)).0 == LLC_ERR_BAD_DATA)
        #expect(llc_edid_parse(nil, 0, nil) == LLC_ERR_INVALID_ARGUMENT)
    }

    @Test func reportsEachKindOfDamage() throws {
        func offsets(_ edit: (inout [UInt8]) -> Void) throws -> [Int] {
            var bytes = [UInt8](try built())
            edit(&bytes)
            return codec.summarize(fixingChecksums(Data(bytes))).issues.map(\.offset)
        }
        #expect(try offsets { $0[0] = 1 } == [0])                    // header
        #expect(try offsets { $0[126] = 3 } == [126])                // missing extensions
        #expect(try offsets { $0[126] = 0 } == [128])                // extra block
        #expect(try offsets { $0[56] = 0; $0[58] &= 0x0f } == [54])  // DTD without active width
        #expect(try offsets { $0[130] = 2 } == [130])                // impossible DTD offset
        #expect(try offsets { $0[132] = 0x5f } == [132])             // data block past its area
        #expect(try offsets { $0[54] = 0; $0[55] = 0; $0[57] = 0 } == [54]) // no preferred mode
        #expect(codec.summarize(try built() + Data(count: 1)).issues.first?.offset == 0)
        var oversized = try built()
        oversized.append(Data(count: 512))
        #expect(!codec.summarize(oversized).isWritable)
    }

    @Test func keepsFatalIssuesWhenTheListIsTooShort() throws {
        var bytes = [UInt8](try built())
        bytes[54] = 0
        bytes[55] = 0  // non-fatal, found first
        bytes[130] = 2 // fatal, found later
        bytes = [UInt8](fixingChecksums(Data(bytes)))
        var issue = llc_edid_issue()
        var count = 0
        let status = bytes.withUnsafeBufferPointer { llc_edid_validate($0.baseAddress, $0.count, &issue, 1, &count) }
        #expect(status == LLC_ERR_BUFFER_TOO_SMALL)
        #expect(count == 1)
        #expect(issue.fatal)
        #expect(issue.offset == 130)
    }

    @Test func hostileInputDoesNotCrash() throws {
        var random = SeededGenerator(seed: 7)
        let good = [UInt8](try built(.p2160at60, .dolbyDigital))
        for round in 0..<4000 {
            var bytes = good
            if round % 2 == 0 {
                for _ in 0..<8 { bytes[Int.random(in: 0..<bytes.count, using: &random)] = .random(in: 0...255, using: &random) }
            } else {
                let count = Int.random(in: 0...600, using: &random)
                bytes = (0..<count).map { _ in .random(in: 0...255, using: &random) }
                if count >= 128 { bytes.replaceSubrange(0..<8, with: good[0..<8]) }
            }
            if round % 4 == 0, bytes.count >= 256 { bytes[128] = 2; bytes[129] = 3; bytes[126] = 3 }
            _ = codec.summarize(Data(bytes))
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
