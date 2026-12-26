import CaptureContracts
import Foundation
@testable import EDIDDevices

let flashUSB = USBIdentity(vendorID: 0x345f, productID: 0x2130, locationID: 0x2200000)
let flashDevice = device(.experimental(.ms2130Flash, risk: "test"), usb: flashUSB)

/// A synthetic MS2130 firmware in a flash of `size` bytes. The version bytes are outside the header sum.
func makeFirmware(edid: Data = makeEDID(), size: Int = 0x1_0000) -> Data {
    let codeLength = 0x800
    var image = [UInt8](repeating: 0xff, count: size)
    image.replaceSubrange(0..<0x30, with: [UInt8](repeating: 0, count: 0x30))
    image.replaceSubrange(0..<4, with: [0x3c, 0xc3, UInt8(codeLength >> 8), UInt8(codeLength & 0xff)])
    image.replaceSubrange(0x0c..<0x10, with: [1, 2, 3, 4])
    for i in 0x30..<0x30 + codeLength { image[i] = UInt8(truncatingIfNeeded: i * 7 + i >> 8) }
    image.replaceSubrange(0x400..<0x400 + edid.count, with: edid)
    let trailer = 0x30 + codeLength
    let header = (image[2..<0x0c] + image[0x10..<0x30]).reduce(0) { $0 + Int($1) }
    let code = image[0x30..<trailer].reduce(0) { $0 + Int($1) }
    image.replaceSubrange(trailer..<trailer + 4, with: [header >> 8, header, code >> 8, code].map { UInt8(truncatingIfNeeded: $0) })
    return Data(image)
}

/// The chip behind its HID reports: registers, a page buffer and a NOR flash whose addresses wrap.
final class FakeFlashChannel: HIDFeatureChannel {
    var flash: [UInt8]
    var chip: UInt8 = 0x00
    /// False reads blank past the end instead of wrapping around.
    var wraps = true
    /// Throws to stop the chip answering a report.
    var onReport: ([UInt8]) throws -> Void = { _ in }
    /// Changes what an erase followed by programming leaves behind. Counts erases from 1.
    var corrupt: (Int, inout [UInt8]) -> Void = { _, _ in }
    private(set) var reports: [[UInt8]] = []
    private(set) var erases = 0

    private var xdata: [Int: UInt8] = [:]
    private(set) var sfr: [UInt8: UInt8] = [0xa0: 0x01, 0xb0: 0x3c]
    private var buffer = [UInt8](repeating: 0, count: 256)
    private var pending: (address: Int, length: Int, data: [UInt8])?
    private var reply = [UInt8](repeating: 0, count: 8)

    init(_ image: Data = makeFirmware()) { flash = [UInt8](image) }

    var image: Data { Data(flash) }
    var spiEnabled: Bool { xdata[0xf01f] == 0x10 }

    func send(_ report: [UInt8]) throws {
        try onReport(report)
        reports.append(report)
        reply = report
        let address = Int(report[1]) << 8 | Int(report[2])
        switch report[0] {
        case 0xb5: reply[3] = address == 0xf800 ? chip : xdata[address] ?? 0
        case 0xb6: xdata[address] = report[3]
        case 0xc5: reply[2] = sfr[report[1]] ?? 0
        case 0xc6: sfr[report[1]] = report[2]
        case 0xf7 where spiEnabled:
            if report[1] == 1 {
                load(Int(report[2]) << 16 | Int(report[3]) << 8 | Int(report[4]))
            } else {
                let offset = Int(report[5]) << 8 | Int(report[6])
                reply = Array(buffer[offset..<offset + 8])
            }
        case 0xf8 where spiEnabled:
            if report[1] == 1 {
                pending = (Int(report[2]) << 16 | Int(report[3]) << 8 | Int(report[4]),
                           Int(report[5]) << 8 | Int(report[6]), [])
            } else {
                program(Array(report[2..<8]))
            }
        case 0xfe where spiEnabled:
            erases += 1
            flash = [UInt8](repeating: 0xff, count: flash.count)
        default: reply = [UInt8](repeating: 0, count: 8)
        }
    }

    func receive() throws -> [UInt8] { reply }

    private func load(_ address: Int) {
        for i in 0..<256 {
            let at = address + i
            buffer[i] = at < flash.count || wraps ? flash[at % flash.count] : 0xff
        }
    }

    private func program(_ bytes: [UInt8]) {
        guard var page = pending else { return }
        page.data += bytes.prefix(page.length - page.data.count)
        pending = page
        guard page.data.count == page.length else { return }
        // NOR flash can only clear bits.
        for (i, byte) in page.data.enumerated() { flash[(page.address + i) % flash.count] &= byte }
        pending = nil
        if page.address + page.length == flash.count { corrupt(erases, &flash) }
    }
}

struct FlashRig {
    let chip: FakeFlashChannel
    let directory: URL
    let service: SafeEDIDService

    init(_ chip: FakeFlashChannel = FakeFlashChannel(), enabled: Bool = true, directory: URL? = nil) {
        let folder = directory ?? FileManager.default.temporaryDirectory
            .appending(path: "edid-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.chip = chip
        self.directory = folder
        nonisolated(unsafe) let channel = chip
        service = SafeEDIDService(backupDirectory: folder) { device, _ in
            try MS2130Transport(usb: device.usb!, channel: channel)
        }
        service.allowsExperimentalWrites = enabled
    }

    func write(_ edid: Data = makeEDID(serial: 2), confirmation: String? = "WRITE") async throws {
        try await service.write(edid, to: flashDevice, typedConfirmation: confirmation) { _ in }
    }

    func restore(_ backup: EDIDBackup) async throws {
        try await service.restore(backup, to: flashDevice, typedConfirmation: "WRITE") { _ in }
    }
}
