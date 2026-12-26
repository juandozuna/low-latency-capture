import CaptureContracts
import Foundation
import LLCCore
import Testing
@testable import CoreBridge

private enum Chip: CaseIterable {
    case ms2109, ms2130

    func validate(_ image: Data) throws {
        try self == .ms2109 ? MS2109Image.validate(image) : MS2130Image.validate(image)
    }
    func extract(_ image: Data) throws -> Data {
        try self == .ms2109 ? MS2109Image.extractEDID(image) : MS2130Image.extractEDID(image)
    }
    func replace(_ image: Data, _ edid: Data) throws -> Data {
        try self == .ms2109 ? MS2109Image.replacingEDID(in: image, with: edid)
                            : MS2130Image.replacingEDID(in: image, with: edid)
    }

    var size: Int { self == .ms2109 ? 2048 : 0xb000 }
    var codeLength: Int { self == .ms2109 ? 0x6c7 : 0xa000 }
    var trailer: Int { 0x30 + codeLength }
    var usualOffset: Int { self == .ms2109 ? 0x182 : 0x5000 }

    /// Recomputes the trailer the way the chip expects it.
    func seal(_ image: inout [UInt8]) {
        let header = self == .ms2109 ? Array(image[2..<0x30]) : Array(image[2..<0x0c] + image[0x10..<0x30])
        for (at, part) in [(trailer, header[...]), (trailer + 2, image[0x30..<trailer])] {
            let sum = part.reduce(UInt16(0)) { $0 &+ UInt16($1) }
            image[at] = UInt8(sum >> 8)
            image[at + 1] = UInt8(sum & 0xff)
        }
    }

    /// Made up, no vendor code.
    func image(edidAt offset: Int? = nil, edid: Data? = nil) throws -> [UInt8] {
        var image = [UInt8](repeating: 0xff, count: size)
        image[0] = self == .ms2109 ? 0xa5 : 0x3c
        image[1] = self == .ms2109 ? 0x5a : 0xc3
        image[2] = UInt8(codeLength >> 8)
        image[3] = UInt8(codeLength & 0xff)
        for i in 4..<0x30 { image[i] = UInt8(i) }
        for i in 0x30..<trailer { image[i] = UInt8(truncatingIfNeeded: (i - 0x30) &* 7) }
        let at = offset ?? usualOffset
        image.replaceSubrange(at..<at + 256, with: try edid ?? built())
        seal(&image)
        return image
    }
}

struct MacroSiliconTests {
    @Test(arguments: Chip.allCases)
    fileprivate func findsTheEDIDWhereverItIs(chip: Chip) throws {
        for offset in [chip.usualOffset, 0x30, 0x233, chip.trailer - 256] {
            let image = Data(try chip.image(edidAt: offset))
            try chip.validate(image)
            #expect(try chip.extract(image) == built())
        }
    }

    @Test(arguments: Chip.allCases)
    fileprivate func replacementChangesOnlyEDIDAndTrailer(chip: Chip) throws {
        let original = Data(try chip.image())
        let new = try built(.p2160at60, .dolbyDigital)
        let changed = try chip.replace(original, new)
        #expect(changed.count == original.count)
        try chip.validate(changed)
        #expect(try chip.extract(changed) == new)
        let edid = chip.usualOffset..<chip.usualOffset + 256
        for change in codec.diff(original, changed) {
            #expect(edid.contains(change.offset) || (chip.trailer..<chip.trailer + 4).contains(change.offset),
                    "offset \(change.offset)")
        }
        #expect(try chip.replace(changed, built()) == original)
    }

    @Test(arguments: Chip.allCases)
    fileprivate func refusesLayoutsItDoesNotKnow(chip: Chip) throws {
        func expect(_ error: CoreError, seal: Bool = true, _ edit: (inout [UInt8]) throws -> Void) throws {
            var image = try chip.image()
            try edit(&image)
            if seal { chip.seal(&image) }
            #expect(throws: error) { try chip.validate(Data(image)) }
            #expect(throws: error) { try chip.extract(Data(image)) }
            #expect(throws: error) { try chip.replace(Data(image), built()) }
        }
        try expect(.unsupported) { $0[0] = 0x96 }                                  // magic
        try expect(.badData, seal: false) { $0[0x100] ^= 1 }                       // damaged code
        try expect(.badData, seal: false) { $0[5] ^= 1 }                           // damaged header
        try expect(.badData, seal: false) { $0[2] = 0xff; $0[3] = 0xff }           // length past the end
        try expect(.badData) { $0[chip.usualOffset + 40] ^= 1 }                    // EDID checksum
        try expect(.badData) { $0[chip.usualOffset + 200] ^= 1 }                   // extension checksum
        try expect(.unsupported) { $0[chip.usualOffset] = 1 }                      // no EDID
        let second = [UInt8](try built())
        try expect(.unsupported) { $0.replaceSubrange(0x40..<0x40 + 256, with: second) } // two EDIDs
    }

    @Test(arguments: Chip.allCases)
    fileprivate func refusesTruncatedAndEmptyImages(chip: Chip) throws {
        let image = Data(try chip.image())
        for length in [0, 1, 4, 0x30, 0x100, chip.trailer, chip.trailer + 3] {
            #expect(throws: CoreError.self) { try chip.validate(image.prefix(length)) }
        }
    }

    @Test(arguments: Chip.allCases)
    fileprivate func refusesBadReplacements(chip: Chip) throws {
        let image = Data(try chip.image())
        var broken = try built()
        broken[60] ^= 1
        #expect(throws: CoreError.badData) { try chip.replace(image, broken) }
        #expect(throws: CoreError.unsupported) { try chip.replace(image, built().prefix(128)) }
        #expect(throws: CoreError.self) { try chip.replace(image, Data()) }
    }

    @Test func ms2109RefusesWrappedEEPROM() throws {
        let image = try Chip.ms2109.image()
        let wrapped = Data(image[0..<1024] + image[0..<1024])
        #expect(throws: CoreError.unsupported) { try MS2109Image.validate(wrapped) }
    }

    @Test func ms2130VersionBytesAreOutsideTheHeaderSum() throws {
        var image = try Chip.ms2130.image()
        image.replaceSubrange(0x0c..<0x10, with: [0x20, 0x23, 0x04, 0x22])
        try MS2130Image.validate(Data(image))
    }

    @Test func cFunctionsRejectMissingArguments() {
        var offset = 0, size = 0
        #expect(llc_ms2109_validate(nil, 2048) == LLC_ERR_INVALID_ARGUMENT)
        #expect(llc_ms2130_find_edid(nil, 0, &offset, &size) == LLC_ERR_INVALID_ARGUMENT)
        #expect(llc_ms2109_find_edid(nil, 0, nil, nil) == LLC_ERR_INVALID_ARGUMENT)
        #expect(llc_ms2130_replace_edid(nil, 0, nil, 0) == LLC_ERR_INVALID_ARGUMENT)
        #expect(CoreError.unsupported.errorDescription != nil)
    }
}
