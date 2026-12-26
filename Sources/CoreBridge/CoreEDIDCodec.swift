import CaptureContracts
import Foundation
import LLCCore

public struct CoreEDIDCodec: EDIDCodec {
    public init() {}

    public func summarize(_ data: Data) -> EDIDSummary {
        let bytes = [UInt8](data)
        var info = llc_edid_info()
        // A failed parse leaves `info` empty; the issues below say why.
        let parsed = bytes.withUnsafeBufferPointer { llc_edid_parse($0.baseAddress, $0.count, &info) == LLC_OK }
        let modes = Self.elements(of: info.modes, as: llc_video_mode.self, count: parsed ? info.mode_count : 0)
        let audio = Self.elements(of: info.audio, as: llc_audio_descriptor.self, count: parsed ? info.audio_count : 0)
        return EDIDSummary(
            name: Self.string(info.name), manufacturer: Self.string(info.manufacturer),
            modes: (modes.filter(\.preferred) + modes.filter { !$0.preferred }).map(Self.describe),
            audio: audio.map(Self.describe), supportsHDR10: info.supports_hdr10, issues: issues(bytes))
    }

    public func build(_ choice: EDIDChoice, name: String) throws -> Data {
        var spec = llc_edid_spec()
        // The descriptor holds 13 printable ASCII characters.
        let folded = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let ascii = folded.unicodeScalars.filter { (0x20..<0x7f).contains($0.value) }.prefix(13).map { UInt8($0.value) }
        withUnsafeMutableBytes(of: &spec.name) { $0.copyBytes(from: ascii) }

        var mode = llc_video_mode()
        (mode.width, mode.height, mode.refresh_hz) = switch choice.preset {
        case .p1080at60: (1920, 1080, 60)
        case .p1080at120: (1920, 1080, 120)
        case .p1440at60: (2560, 1440, 60)
        case .p2160at60: (3840, 2160, 60)
        }
        spec.mode_count = 1
        withUnsafeMutableBytes(of: &spec.modes) { $0.storeBytes(of: mode, as: llc_video_mode.self) }

        let descriptors = Self.descriptors(for: choice.audio)
        spec.audio_count = descriptors.count
        withUnsafeMutableBytes(of: &spec.audio) { raw in
            for (index, descriptor) in descriptors.enumerated() {
                raw.storeBytes(of: descriptor, toByteOffset: index * MemoryLayout<llc_audio_descriptor>.stride,
                               as: llc_audio_descriptor.self)
            }
        }

        var out = [UInt8](repeating: 0, count: Int(LLC_EDID_MAX_SIZE))
        var size = 0
        try CoreError.check(out.withUnsafeMutableBufferPointer { llc_edid_build(&spec, $0.baseAddress, $0.count, &size) })
        return Data(out.prefix(size))
    }

    public func diff(_ before: Data, _ after: Data) -> [ByteChange] {
        let old = [UInt8](before), new = [UInt8](after)
        return (0..<max(old.count, new.count)).compactMap { offset in
            let a = offset < old.count ? old[offset] : nil
            let b = offset < new.count ? new[offset] : nil
            return a == b ? nil : ByteChange(offset: offset, before: a, after: b)
        }
    }

    // MARK: - Readable text

    private func issues(_ bytes: [UInt8]) -> [EDIDIssue] {
        var found = [llc_edid_issue](repeating: llc_edid_issue(), count: Int(LLC_EDID_MAX_ISSUES))
        var count = 0
        let status = bytes.withUnsafeBufferPointer { data in
            found.withUnsafeMutableBufferPointer { out in
                llc_edid_validate(data.baseAddress, data.count, out.baseAddress, out.count, &count)
            }
        }
        // Empty data has no base address, which the core reports as an invalid argument.
        guard status == LLC_OK || status == LLC_ERR_BUFFER_TOO_SMALL else {
            return [EDIDIssue(message: Self.message(for: LLC_EDID_ISSUE_BAD_LENGTH.rawValue), offset: 0, isFatal: true)]
        }
        return found.prefix(count).map {
            EDIDIssue(message: Self.message(for: numericCast($0.code)), offset: Int($0.offset), isFatal: $0.fatal)
        }
    }

    private static func message(for code: llc_edid_issue_code.RawValue) -> String {
        switch llc_edid_issue_code(rawValue: code) {
        case LLC_EDID_ISSUE_BAD_LENGTH: "The EDID has the wrong length."
        case LLC_EDID_ISSUE_BAD_HEADER: "The data does not start with an EDID header."
        case LLC_EDID_ISSUE_BAD_CHECKSUM: "A block checksum is wrong."
        case LLC_EDID_ISSUE_MISSING_EXTENSION: "An extension block is announced but missing."
        case LLC_EDID_ISSUE_BAD_DTD: "A detailed timing is impossible."
        case LLC_EDID_ISSUE_BAD_DATA_BLOCK: "A data block in the extension is malformed."
        case LLC_EDID_ISSUE_NO_PREFERRED_MODE: "No preferred video mode is given."
        default: "The EDID has an unknown problem."
        }
    }

    private static func describe(_ mode: llc_video_mode) -> String {
        // CVT 1440p60 runs at 59.95 Hz and reads as 60; 59.94 stays 59.94.
        let rounded = mode.refresh_hz.rounded()
        let rate = abs(mode.refresh_hz - rounded) < 0.055 ? String(Int(rounded)) : String(format: "%.2f", mode.refresh_hz)
        return "\(mode.width) x \(mode.height)\(mode.interlaced ? " interlaced" : "") at \(rate) Hz"
    }

    private static func describe(_ audio: llc_audio_descriptor) -> String {
        let name = switch Int(audio.format) {
        case Int(LLC_AUDIO_LPCM.rawValue): "PCM"
        case Int(LLC_AUDIO_AC3.rawValue): "Dolby Digital"
        case Int(LLC_AUDIO_DTS.rawValue): "DTS"
        case Int(LLC_AUDIO_EAC3.rawValue): "Dolby Digital Plus"
        case Int(LLC_AUDIO_DTS_HD.rawValue): "DTS-HD"
        case Int(LLC_AUDIO_TRUEHD.rawValue): "Dolby TrueHD"
        default: "Audio format \(audio.format)"
        }
        let rates = ["32", "44.1", "48", "88.2", "96", "176.4", "192"]
        let highest = rates.indices.last { audio.rate_mask & (1 << $0) != 0 }
        let upTo = highest.map { ", up to \(rates[$0]) kHz" } ?? ""
        return "\(name), \(audio.max_channels) channels\(upTo)"
    }

    private static func descriptors(for capability: EDIDAudioCapability) -> [llc_audio_descriptor] {
        // Rates 32, 44.1 and 48 kHz. The last byte is the PCM sample sizes, or the AC-3 bit rate / 8 kbit/s.
        func pcm(_ channels: UInt8) -> llc_audio_descriptor {
            llc_audio_descriptor(format: UInt8(LLC_AUDIO_LPCM.rawValue), max_channels: channels, rate_mask: 0x07, detail: 0x07)
        }
        return switch capability {
        case .stereo: [pcm(2)]
        case .pcm51: [pcm(6)]
        case .pcm71: [pcm(8)]
        // Stereo PCM must stay listed next to any compressed format.
        case .dolbyDigital:
            [pcm(2), llc_audio_descriptor(format: UInt8(LLC_AUDIO_AC3.rawValue), max_channels: 6, rate_mask: 0x07, detail: 80)]
        }
    }

    // MARK: - C arrays arrive as tuples

    private static func elements<Tuple, Element>(of tuple: Tuple, as _: Element.Type, count: Int) -> [Element] {
        withUnsafeBytes(of: tuple) { Array($0.bindMemory(to: Element.self).prefix(count)) }
    }

    private static func string<Tuple>(_ tuple: Tuple) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
