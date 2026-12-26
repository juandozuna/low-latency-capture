// The command set is ported from github.com/BertoldVdb/ms-tools, folder mshal (commit 967bb58),
// and the checks around it from github.com/probonopd/ms21xx-edid (commit 1732159).
// Their licences follow.
//
// --- ms-tools ---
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
//
// --- ms21xx-edid ---
// BSD 2-Clause License
//
// Copyright (c) 2026 Simon Peter
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// 1. Redistributions of source code must retain the above copyright notice, this
//    list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright notice,
//    this list of conditions and the following disclaimer in the documentation
//    and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
// FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
// DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
// SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
// CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
// OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

// Only mask-ROM commands are used (ms-cli --no-patch). No code is ever uploaded to the chip.

import CaptureContracts
import Foundation

/// One 8-byte HID feature report each way, report ID 0.
protocol HIDFeatureChannel: AnyObject {
    func send(_ report: [UInt8]) throws
    func receive() throws -> [UInt8]
}

public final class MS2109Transport: ImageTransport {
    static let imageSize = 2048
    static let reportSize = 8
    private static let readXDATA: UInt8 = 0xb5
    private static let readEEPROM: UInt8 = 0xe5
    private static let writeEEPROM: UInt8 = 0xe6
    private static let readPayload = 5
    /// The ROM keeps the chip type here.
    private static let chipRegister = 0xf800
    private static let chipMS2109: UInt8 = 0xa7

    public let identity: ImageTransportIdentity
    private let channel: any HIDFeatureChannel

    public convenience init(usb: USBIdentity) throws {
        guard usb.vendorID == 0x534d, usb.productID == 0x2109 else {
            throw EDIDWriteError.notSupported("\(usb.label) is not an MS2109")
        }
        try self.init(usb: usb, channel: IOHIDChannel(usb: usb))
    }

    init(usb: USBIdentity, channel: any HIDFeatureChannel) throws {
        identity = ImageTransportIdentity(usb: usb, method: .ms2109EEPROM)
        self.channel = channel
        try confirmChip()
    }

    public func readImage(progress: (Double) -> Void) throws -> Data {
        try confirmChip()
        var image = [UInt8]()
        image.reserveCapacity(Self.imageSize)
        while image.count < Self.imageSize {
            let reply = try exchange(Self.readEEPROM, address: image.count)
            image += reply[3..<3 + min(Self.readPayload, Self.imageSize - image.count)]
            progress(Double(image.count) / Double(Self.imageSize))
        }
        // A smaller EEPROM ignores the high address bits and reads back repeated. Writing 2 KB
        // to it would overwrite its start with the end of the image.
        let half = Self.imageSize / 2
        guard image[..<half] != image[half...] else {
            throw EDIDWriteError.notSupported("The two halves of the EEPROM read the same, so it is probably smaller than 2 KB")
        }
        return Data(image)
    }

    public func writeImage(_ image: Data, progress: (Double) -> Void) throws {
        guard image.count == Self.imageSize else { throw EDIDWriteError.unknownImage }
        try confirmChip()
        // One byte per command. The ROM waits for the EEPROM itself.
        for (address, byte) in image.enumerated() {
            _ = try exchange(Self.writeEEPROM, address: address, value: byte)
            progress(Double(address + 1) / Double(Self.imageSize))
        }
    }

    private func confirmChip() throws {
        guard try exchange(Self.readXDATA, address: Self.chipRegister)[3] == Self.chipMS2109 else {
            throw EDIDWriteError.notSupported("This card does not answer as an MS2109")
        }
    }

    /// The reply must repeat the command and address.
    private func exchange(_ command: UInt8, address: Int, value: UInt8 = 0) throws -> [UInt8] {
        let request: [UInt8] = [command, UInt8(address >> 8), UInt8(address & 0xff), value, 0, 0, 0, 0]
        try channel.send(request)
        let reply = try channel.receive()
        guard reply.count >= Self.reportSize, reply[..<3] == request[..<3] else {
            throw EDIDWriteError.transport("The card gave an unexpected reply")
        }
        return reply
    }
}
