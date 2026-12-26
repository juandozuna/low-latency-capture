import Foundation
import LLCCore

/// MS2109 2 KB EEPROM images. Every method throws `CoreError`.
public enum MS2109Image {
    public static func validate(_ image: Data) throws {
        try MacroSilicon.validate(image, llc_ms2109_validate)
    }
    public static func extractEDID(_ image: Data) throws -> Data {
        try MacroSilicon.extract(image, llc_ms2109_find_edid)
    }
    /// Returns a copy of `image` carrying `edid`; only the EDID and the checksum trailer differ.
    public static func replacingEDID(in image: Data, with edid: Data) throws -> Data {
        try MacroSilicon.replace(image, edid, llc_ms2109_replace_edid)
    }
}

/// MS2130 SPI flash images. Untested on hardware. Every method throws `CoreError`.
public enum MS2130Image {
    public static func validate(_ image: Data) throws {
        try MacroSilicon.validate(image, llc_ms2130_validate)
    }
    public static func extractEDID(_ image: Data) throws -> Data {
        try MacroSilicon.extract(image, llc_ms2130_find_edid)
    }
    /// Returns a copy of `image` carrying `edid`; only the EDID and the checksum trailer differ.
    public static func replacingEDID(in image: Data, with edid: Data) throws -> Data {
        try MacroSilicon.replace(image, edid, llc_ms2130_replace_edid)
    }
}

private enum MacroSilicon {
    typealias Validate = (UnsafePointer<UInt8>?, Int) -> llc_status
    typealias Find = (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int>?) -> llc_status
    typealias Replace = (UnsafeMutablePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int) -> llc_status

    static func validate(_ image: Data, _ function: Validate) throws {
        try CoreError.check([UInt8](image).withUnsafeBufferPointer { function($0.baseAddress, $0.count) })
    }

    static func extract(_ image: Data, _ function: Find) throws -> Data {
        let bytes = [UInt8](image)
        var offset = 0, size = 0
        try CoreError.check(bytes.withUnsafeBufferPointer { function($0.baseAddress, $0.count, &offset, &size) })
        return Data(bytes[offset..<offset + size])
    }

    static func replace(_ image: Data, _ edid: Data, _ function: Replace) throws -> Data {
        var bytes = [UInt8](image)
        let status = bytes.withUnsafeMutableBufferPointer { out in
            [UInt8](edid).withUnsafeBufferPointer { function(out.baseAddress, out.count, $0.baseAddress, $0.count) }
        }
        try CoreError.check(status)
        return Data(bytes)
    }
}
