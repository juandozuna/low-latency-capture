// The command set is ported from github.com/BertoldVdb/ms-tools (commit 967bb58): mshal/hal.go,
// hal_rom.go, hal_region.go, hal_patch_gpio.go and hal_flash.go, as run by ms-cli --no-patch.
// Its licence follows.
//
// MIT License
//
// Copyright (c) 2021 Bertold Van den Bergh
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

// Never tested on hardware. No code is uploaded to the chip.

import CaptureContracts
import Foundation

/// The whole SPI flash of an MS2130, which holds its firmware.
///
/// The only erase command known erases everything, so a write rewrites the whole flash. The reference has
/// no way to ask for the flash size; it is found from where the addresses wrap around.
public final class MS2130Transport: ImageTransport {
    private static let readXDATA: UInt8 = 0xb5
    private static let writeXDATA: UInt8 = 0xb6
    private static let readSFR: UInt8 = 0xc5
    private static let writeSFR: UInt8 = 0xc6
    private static let flashRead: UInt8 = 0xf7
    private static let flashWrite: UInt8 = 0xf8
    private static let flashErase: UInt8 = 0xfe

    private static let chipRegister = 0xf800
    /// Weak: the reference itself notes that many chips would answer zero.
    private static let chipMS2130: UInt8 = 0x00
    private static let pinMuxRegister = 0xf01f
    private static let port2: UInt8 = 0xa0
    private static let port3: UInt8 = 0xb0
    private static let spiOutputs: UInt8 = 1 << 2 | 1 << 3 | 1 << 4
    private static let spiInputs: UInt8 = 1 << 5

    static let pageSize = 256
    private static let readChunk = 8
    private static let writeChunk = 6
    /// The firmware alone is larger than half of this.
    static let smallestFlash = 0x1_0000
    /// Three address bytes cannot show a wrap at 16 MB.
    static let largestFlash = 0x80_0000
    private static let firmwareMagic: [UInt8] = [0x3c, 0xc3]

    public let identity: ImageTransportIdentity
    private let channel: any HIDFeatureChannel
    private(set) var flashSize: Int?
    private var assumedSize: Int?

    public convenience init(usb: USBIdentity) throws {
        guard Self.matches(usb) else { throw EDIDWriteError.notSupported("\(usb.label) is not an MS2130") }
        try self.init(usb: usb, channel: IOHIDChannel(usb: usb))
    }

    init(usb: USBIdentity, channel: any HIDFeatureChannel) throws {
        guard Self.matches(usb) else { throw EDIDWriteError.notSupported("\(usb.label) is not an MS2130") }
        identity = ImageTransportIdentity(usb: usb, method: .ms2130Flash)
        self.channel = channel
        try confirmChip()
    }

    private static func matches(_ usb: USBIdentity) -> Bool { usb.vendorID == 0x345f && usb.productID == 0x2130 }

    public func assumeSize(_ size: Int) { assumedSize = size }

    public func readImage(progress: (Double) -> Void) throws -> Data {
        var done = 0
        do {
            try confirmChip()
            try enableSPI()
            var share = 0.0
            if flashSize == nil {
                flashSize = try findSize()
                share = 0.5
                progress(share)
            }
            guard let size = flashSize else { throw EDIDWriteError.unknownImage }
            var image = [UInt8]()
            image.reserveCapacity(size)
            while done < size {
                image += try readPage(done)
                done += Self.pageSize
                progress(share + (1 - share) * Double(done) / Double(size))
            }
            return Data(image)
        } catch let error as EDIDWriteError {
            throw Self.explained(error, "while its flash was being read, at byte \(done)")
        }
    }

    public func writeImage(_ image: Data, progress: (Double) -> Void) throws {
        // Only a size established by a read of this card may be erased and rewritten.
        guard let size = flashSize, image.count == size else { throw EDIDWriteError.unknownImage }
        let bytes = [UInt8](image)
        var done = 0
        do {
            try confirmChip()
            try enableSPI()
            _ = try exchange([Self.flashErase])
            while done < size {
                try writePage(bytes[done..<done + Self.pageSize], at: done)
                done += Self.pageSize
                progress(Double(done) / Double(size))
            }
        } catch let error as EDIDWriteError {
            throw Self.explained(error, "while its flash was being written, after \(done) of \(size) bytes")
        }
    }

    private static func explained(_ error: EDIDWriteError, _ when: String) -> EDIDWriteError {
        switch error {
        case .deviceNotFound: .transport("The card stopped answering \(when)")
        case .transport(let reason): .transport("\(reason), \(when)")
        default: error
        }
    }

    // MARK: Size

    /// The smallest size at which the whole content repeats, and keeps repeating at every doubling.
    private func findSize() throws -> Int {
        let first = try readPage(0)
        guard first.starts(with: Self.firmwareMagic) else {
            // A half-written flash has nothing to compare with.
            if let assumedSize, Self.isFlashSize(assumedSize) { return assumedSize }
            throw Self.unknownSize("it does not start with a firmware header")
        }
        // Loaded before each probe: a buffer that did not reload would otherwise look like a wrap.
        let other = Self.pageSize
        guard try readPage(other) != first else { throw Self.unknownSize("its first two pages are the same") }

        var size = Self.smallestFlash
        while size <= Self.largestFlash {
            if try repeats(first, at: size, after: other), try mirrors(size) { return size }
            size *= 2
        }
        throw Self.unknownSize("its addresses never wrap around")
    }

    private func repeats(_ first: [UInt8], at size: Int, after other: Int) throws -> Bool {
        var address = size
        while address <= Self.largestFlash {
            _ = try readPage(other)
            guard try readPage(address) == first else { return false }
            address *= 2
        }
        return true
    }

    private func mirrors(_ size: Int) throws -> Bool {
        for address in stride(from: 0, to: size, by: Self.pageSize) {
            guard try readPage(address) == readPage(size + address) else { return false }
        }
        return true
    }

    private static func isFlashSize(_ size: Int) -> Bool {
        size >= smallestFlash && size <= largestFlash && size & (size - 1) == 0
    }

    private static func unknownSize(_ why: String) -> EDIDWriteError {
        .notSupported("The size of the card's flash cannot be established, because \(why)")
    }

    // MARK: Flash

    /// The chip copies a page into its buffer, which is then read eight bytes at a time.
    private func readPage(_ address: Int) throws -> [UInt8] {
        let load: [UInt8] = [Self.flashRead, 0x01, UInt8(address >> 16 & 0xff), UInt8(address >> 8 & 0xff), 0,
                             UInt8(Self.pageSize >> 8), UInt8(Self.pageSize & 0xff)]
        _ = try exchange(load)
        var page = [UInt8]()
        page.reserveCapacity(Self.pageSize)
        for offset in stride(from: 0, to: Self.pageSize, by: Self.readChunk) {
            page += try exchange([Self.flashRead, 0, 0, 0, 0, 0, UInt8(offset)])
        }
        return page
    }

    private func writePage(_ page: ArraySlice<UInt8>, at address: Int) throws {
        var report: [UInt8] = [Self.flashWrite, 0x01, UInt8(address >> 16 & 0xff), UInt8(address >> 8 & 0xff),
                               UInt8(address & 0xff), UInt8(page.count >> 8), UInt8(page.count & 0xff), 0]
        _ = try exchange(report)
        report[1] = 0x00
        for start in stride(from: page.startIndex, to: page.endIndex, by: Self.writeChunk) {
            let chunk = page[start..<min(start + Self.writeChunk, page.endIndex)]
            // As in the reference, a short last chunk leaves the previous bytes behind it.
            report.replaceSubrange(2..<2 + chunk.count, with: chunk)
            _ = try exchange(report)
        }
    }

    // MARK: Registers

    private func confirmChip() throws {
        guard try readRegister(Self.chipRegister) == Self.chipMS2130 else {
            throw EDIDWriteError.notSupported("This card does not answer as an MS2130")
        }
    }

    /// Hands pins to the SPI flash, in the reference's order.
    private func enableSPI() throws {
        try writeRegister(Self.pinMuxRegister, 0x00)
        var direction = try command([Self.readSFR, Self.port3])[2]
        var state = try command([Self.readSFR, Self.port2])[2]
        // A set direction bit is an input.
        direction = (direction | Self.spiInputs) & ~Self.spiOutputs
        state |= Self.spiOutputs
        _ = try command([Self.writeSFR, Self.port3], value: direction)
        _ = try command([Self.writeSFR, Self.port2], value: state)
        try writeRegister(Self.pinMuxRegister, 0x10)
    }

    private func readRegister(_ address: Int) throws -> UInt8 {
        try command([Self.readXDATA, UInt8(address >> 8), UInt8(address & 0xff)])[3]
    }

    private func writeRegister(_ address: Int, _ value: UInt8) throws {
        _ = try command([Self.writeXDATA, UInt8(address >> 8), UInt8(address & 0xff)], value: value)
    }

    /// Register commands: the reply must repeat the command and address.
    private func command(_ header: [UInt8], value: UInt8? = nil) throws -> [UInt8] {
        let reply = try exchange(header + (value.map { [$0] } ?? []))
        guard reply.starts(with: header) else { throw EDIDWriteError.transport("The card gave an unexpected reply") }
        return reply
    }

    /// Flash replies carry no echo, so only their length can be checked.
    private func exchange(_ bytes: [UInt8]) throws -> [UInt8] {
        var report = bytes
        report += repeatElement(0, count: MS2109Transport.reportSize - report.count)
        try channel.send(report)
        let reply = try channel.receive()
        guard reply.count >= MS2109Transport.reportSize else {
            throw EDIDWriteError.transport("The card gave a short reply")
        }
        return Array(reply.prefix(MS2109Transport.reportSize))
    }
}
