import CaptureContracts
import Foundation
import LLCCore

/// The C core's view of a card image.
struct CardImage {
    let method: EDIDMethod

    /// Throws `.unknownImage` unless the layout and checksums are understood.
    func validate(_ image: Data) throws {
        if method == .ms2109EEPROM, image.count != MS2109Transport.imageSize { throw EDIDWriteError.unknownImage }
        let status = image.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return method == .ms2109EEPROM
                ? llc_ms2109_validate(bytes.baseAddress, bytes.count)
                : llc_ms2130_validate(bytes.baseAddress, bytes.count)
        }
        guard status == LLC_OK else { throw EDIDWriteError.unknownImage }
    }

    func edidRange(in image: Data) throws -> Range<Int> {
        var offset = 0
        var size = 0
        let status = image.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return method == .ms2109EEPROM
                ? llc_ms2109_find_edid(bytes.baseAddress, bytes.count, &offset, &size)
                : llc_ms2130_find_edid(bytes.baseAddress, bytes.count, &offset, &size)
        }
        guard status == LLC_OK, offset >= 0, size > 0, offset <= image.count - size else {
            throw EDIDWriteError.unknownImage
        }
        return offset..<offset + size
    }

    /// Builds the new image and proves that nothing but the EDID and the trailer changed.
    func replacingEDID(in image: Data, with edid: Data) throws -> Data {
        let range = try edidRange(in: image)
        guard edid.count == range.count else {
            throw Self.invalid("The EDID is \(edid.count) bytes, this card needs exactly \(range.count)")
        }
        var bytes = [UInt8](image)
        let length = bytes.count
        let status = edid.withUnsafeBytes { raw in
            let new = raw.bindMemory(to: UInt8.self)
            return method == .ms2109EEPROM
                ? llc_ms2109_replace_edid(&bytes, length, new.baseAddress, new.count)
                : llc_ms2130_replace_edid(&bytes, length, new.baseAddress, new.count)
        }
        // The image was understood and the size fits, so a refusal here is about the EDID.
        guard status == LLC_OK else {
            throw Self.invalid("This card cannot take this EDID. It needs a base block and one CTA extension")
        }
        let result = Data(bytes)
        try validate(result)

        let old = [UInt8](image)
        // BE16 code length at 0x02, code at 0x30, then the two BE16 checksums.
        let trailer = 0x30 + (Int(old[2]) << 8 | Int(old[3]))
        let checksums = trailer..<trailer + 4
        guard result.count == old.count, try edidRange(in: result) == range,
              result.subdata(in: range) == edid,
              old.indices.allSatisfy({ old[$0] == bytes[$0] || range.contains($0) || checksums.contains($0) })
        else { throw EDIDWriteError.unknownImage }
        return result
    }

    /// Refuses anything the validator does not pass completely.
    static func validateEDID(_ edid: Data) throws {
        var raw = [llc_edid_issue](repeating: llc_edid_issue(), count: Int(LLC_EDID_MAX_ISSUES))
        var count = 0
        let capacity = raw.count
        let status = edid.withUnsafeBytes { buffer in
            let bytes = buffer.bindMemory(to: UInt8.self)
            return llc_edid_validate(bytes.baseAddress, bytes.count, &raw, capacity, &count)
        }
        let issues = raw.prefix(max(0, min(count, raw.count))).map {
            EDIDIssue(message: message($0.code), offset: Int($0.offset), isFatal: $0.fatal)
        }
        if issues.contains(where: \.isFatal) { throw EDIDWriteError.invalidEDID(issues) }
        guard status == LLC_OK else {
            throw EDIDWriteError.invalidEDID(issues + [EDIDIssue(message: "The EDID could not be validated", offset: 0, isFatal: true)])
        }
    }

    private static func invalid(_ message: String) -> EDIDWriteError {
        .invalidEDID([EDIDIssue(message: message, offset: 0, isFatal: true)])
    }

    private static func message(_ code: Int32) -> String {
        switch llc_edid_issue_code(rawValue: numericCast(code)) {
        case LLC_EDID_ISSUE_BAD_LENGTH: "Wrong length"
        case LLC_EDID_ISSUE_BAD_HEADER: "Wrong header"
        case LLC_EDID_ISSUE_BAD_CHECKSUM: "Wrong checksum"
        case LLC_EDID_ISSUE_MISSING_EXTENSION: "An extension block is missing"
        case LLC_EDID_ISSUE_BAD_DTD: "Bad timing descriptor"
        case LLC_EDID_ISSUE_BAD_DATA_BLOCK: "Bad data block"
        case LLC_EDID_ISSUE_NO_PREFERRED_MODE: "No preferred mode"
        default: "Problem \(code)"
        }
    }
}
