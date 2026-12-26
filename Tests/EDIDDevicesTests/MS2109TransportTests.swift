import CaptureContracts
import Foundation
import Testing
@testable import EDIDDevices

/// Answers like the MS2109 ROM, with an EEPROM that wraps at its size.
private final class FakeROM: HIDFeatureChannel {
    var eeprom: [UInt8]
    var chip: UInt8 = 0xa7
    private(set) var written = 0
    private var reply = [UInt8]()

    init(size: Int = 2048) { eeprom = Array(makeImage().prefix(size)) }

    func send(_ report: [UInt8]) throws {
        let address = Int(report[1]) << 8 | Int(report[2])
        reply = report
        switch report[0] {
        case 0xb5: reply[3] = address == 0xf800 ? chip : 0
        case 0xe5: for i in 0..<5 { reply[3 + i] = eeprom[(address + i) % eeprom.count] }
        case 0xe6:
            eeprom[address % eeprom.count] = report[3]
            written += 1
        default: Issue.record("Unexpected command \(report[0])")
        }
    }

    func receive() throws -> [UInt8] { reply }
}

struct MS2109TransportTests {
    @Test func readsAndWritesTheWholeImage() throws {
        let rom = FakeROM()
        let transport = try MS2109Transport(usb: usb, channel: rom)
        #expect(try transport.readImage { _ in } == makeImage())
        let new = makeImage(edid: makeEDID(serial: 2))
        try transport.writeImage(new) { _ in }
        #expect(Data(rom.eeprom) == new)
        #expect(rom.written == 2048)
    }

    @Test func otherChipsAreRefused() {
        let rom = FakeROM()
        rom.chip = 0x6a
        #expect(throws: EDIDWriteError.self) { try MS2109Transport(usb: usb, channel: rom) }
        #expect(rom.written == 0)
    }

    @Test(arguments: [256, 512, 1024])
    func smallEEPROMIsRefused(_ size: Int) throws {
        let rom = FakeROM(size: size)
        let transport = try MS2109Transport(usb: usb, channel: rom)
        #expect(throws: EDIDWriteError.self) { try transport.readImage { _ in } }
        #expect(rom.written == 0)
    }

    @Test func shortImageIsNeverWritten() throws {
        let rom = FakeROM()
        let transport = try MS2109Transport(usb: usb, channel: rom)
        #expect(throws: EDIDWriteError.unknownImage) { try transport.writeImage(Data(count: 256)) { _ in } }
        #expect(rom.written == 0)
    }
}
