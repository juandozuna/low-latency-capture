import CaptureContracts
import Foundation
import os
@testable import EDIDDevices

let usb = USBIdentity(vendorID: 0x534d, productID: 0x2109, locationID: 0x1130000)

func device(_ support: EDIDSupport = .writable(.ms2109EEPROM), usb identity: USBIdentity? = usb) -> DeviceDescriptor {
    DeviceDescriptor(id: DeviceID(rawValue: "test"), kind: .usb, name: "Test card", usb: identity, edidSupport: support)
}

private func checksum(_ bytes: ArraySlice<UInt8>) -> UInt8 {
    0 &- bytes.reduce(0, &+)
}

/// A minimal valid 1080p60 EDID with one CTA extension. `serial` makes variants.
func makeEDID(serial: UInt8 = 1) -> Data {
    var e = [UInt8](repeating: 0, count: 256)
    e.replaceSubrange(0..<8, with: [0, 255, 255, 255, 255, 255, 255, 0])
    e.replaceSubrange(8..<13, with: [0x31, 0x83, 0x01, 0x00, serial])
    e.replaceSubrange(17..<25, with: [34, 1, 4, 0x80, 0, 0, 0x78, 0x02])
    e.replaceSubrange(38..<54, with: [UInt8](repeating: 1, count: 16))
    e.replaceSubrange(54..<72, with: [0x02, 0x3a, 0x80, 0x18, 0x71, 0x38, 0x2d, 0x40, 0x58, 0x2c, 0x45, 0, 0, 0, 0, 0, 0, 0x1e])
    e.replaceSubrange(72..<90, with: [0, 0, 0, 0xfc, 0] + Array("TEST\n        ".utf8))
    e[93] = 0x10
    e[111] = 0x10
    e[126] = 1
    e[127] = checksum(e[0..<127])
    e.replaceSubrange(128..<134, with: [0x02, 0x03, 0x06, 0x00, 0x41, 0x90])
    e[255] = checksum(e[128..<255])
    return Data(e)
}

/// A synthetic MS2109 EEPROM image laid out as `llc_core.h` describes.
func makeImage(edid: Data = makeEDID()) -> Data {
    let codeLength = 0x300
    var image = [UInt8](repeating: 0xff, count: 2048)
    image.replaceSubrange(0..<0x30, with: [UInt8](repeating: 0, count: 0x30))
    image.replaceSubrange(0..<4, with: [0xa5, 0x5a, UInt8(codeLength >> 8), UInt8(codeLength & 0xff)])
    for i in 0x30..<0x30 + codeLength { image[i] = UInt8(truncatingIfNeeded: i * 7) }
    image.replaceSubrange(0x182..<0x182 + edid.count, with: edid)
    let trailer = 0x30 + codeLength
    let header = image[2..<0x30].reduce(0) { $0 + Int($1) }
    let code = image[0x30..<trailer].reduce(0) { $0 + Int($1) }
    image.replaceSubrange(trailer..<trailer + 4, with: [header >> 8, header, code >> 8, code].map { UInt8(truncatingIfNeeded: $0) })
    return Data(image)
}

final class FakeTransport: ImageTransport, @unchecked Sendable {
    var identity = ImageTransportIdentity(usb: usb, method: .ms2109EEPROM)
    var image: Data
    private(set) var reads = 0
    private(set) var writes: [Data] = []
    /// Replaces the result of the nth read, starting at 1.
    var onRead: (Int, Data) throws -> Data = { $1 }
    /// Returns what the card holds after the nth write.
    var onWrite: (Int, Data) throws -> Data = { $1 }

    init(_ image: Data = makeImage()) { self.image = image }

    func readImage(progress: (Double) -> Void) throws -> Data {
        reads += 1
        progress(0.5)
        progress(1)
        return try onRead(reads, image)
    }

    func writeImage(_ new: Data, progress: (Double) -> Void) throws {
        writes.append(new)
        progress(0.5)
        image = try onWrite(writes.count, new)
        progress(1)
    }
}

final class ProgressLog: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [Double]())
    var all: [Double] { values.withLock { $0 } }
    var add: @Sendable (Double) -> Void { { value in self.values.withLock { $0.append(value) } } }
}

/// A service over one fake card, with its own backup folder.
struct Rig {
    let card: FakeTransport
    let directory: URL
    let service: SafeEDIDService

    init(_ card: FakeTransport = FakeTransport(), directory: URL? = nil) {
        let folder = directory ?? FileManager.default.temporaryDirectory
            .appending(path: "edid-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.card = card
        self.directory = folder
        service = SafeEDIDService(backupDirectory: folder) { _, _ in card }
    }

    func write(_ edid: Data = makeEDID(serial: 2), to target: DeviceDescriptor = device(),
               confirmation: String? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try await service.write(edid, to: target, typedConfirmation: confirmation, progress: progress)
    }

    func restore(_ backup: EDIDBackup, to target: DeviceDescriptor = device()) async throws {
        try await service.restore(backup, to: target, typedConfirmation: nil) { _ in }
    }
}
