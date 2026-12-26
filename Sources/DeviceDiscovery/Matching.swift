import CaptureContracts
import Foundation

/// Pure rules that join what AVFoundation, IOKit and Core Audio each say about a device.
enum Matching {
    /// A UVC uniqueID is "0x" + location ID (leading zeros dropped) + vendor ID + product ID, in hex.
    static func usbIdentity(fromUniqueID uniqueID: String) -> USBIdentity? {
        guard uniqueID.hasPrefix("0x") else { return nil }
        let hex = uniqueID.dropFirst(2)
        guard (9...16).contains(hex.count), hex.allSatisfy(\.isHexDigit),
              let location = UInt32(hex.dropLast(8), radix: 16),
              let ids = UInt32(hex.suffix(8), radix: 16) else { return nil }
        return USBIdentity(vendorID: UInt16(ids >> 16), productID: UInt16(ids & 0xFFFF), locationID: location)
    }

    struct AudioInput: Equatable {
        var uid: String
        var modelUID: String
        var channels: Int
    }

    /// USB audio has no location property. Its model UID ends in ":VID:PID", and its device UID is
    /// "AppleUSBAudioEngine:maker:product:S:interfaces" where S is the serial number, or the location ID
    /// in hex when there is none. Nil unless exactly one input fits this device and no other.
    static func audioInput(for usb: USBIdentity, serial: String?, others: [(usb: USBIdentity, serial: String?)],
                           inputs: [AudioInput]) -> AudioInput? {
        func token(_ input: AudioInput) -> String? {
            let parts = input.uid.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count >= 5, parts[0] == "AppleUSBAudioEngine" else { return nil }
            return String(parts[parts.count - 2])
        }
        func sameModel(_ input: AudioInput) -> Bool {
            let parts = input.modelUID.split(separator: ":")
            guard parts.count >= 3 else { return false }
            return UInt16(parts[parts.count - 2], radix: 16) == usb.vendorID
                && UInt16(parts[parts.count - 1], radix: 16) == usb.productID
        }
        let candidates = inputs.filter { $0.channels > 0 && sameModel($0) }

        let location = String(usb.locationID, radix: 16)
        let byLocation = candidates.filter { token($0)?.lowercased() == location }
        if byLocation.count == 1 { return byLocation[0] }

        // Cheap cards share serial numbers, so a serial only counts when one device of this model has it.
        guard byLocation.isEmpty, let serial, !serial.isEmpty,
              !others.contains(where: {
                  $0.usb.vendorID == usb.vendorID && $0.usb.productID == usb.productID && $0.serial == serial
              }) else { return nil }
        let bySerial = candidates.filter { token($0) == serial }
        return bySerial.count == 1 ? bySerial[0] : nil
    }

    static func edidSupport(for usb: USBIdentity?) -> EDIDSupport {
        switch usb.map({ ($0.vendorID, $0.productID) }) {
        case (0x534D, 0x2109)?:
            .writable(.ms2109EEPROM)
        case (0x345F, 0x2130)?:
            .experimental(.ms2130Flash, risk: "Writing the EDID erases this card's whole firmware and can permanently break it, and this has never been tested on real hardware.")
        case nil:
            .readOnly(reason: "The app could not identify this device on USB, so it will not write to it.")
        default:
            .readOnly(reason: "The app knows no safe way to change the EDID of this card.")
        }
    }

    static func warnings(wireFormats: [WireFormat], linkSpeed: UInt64?, bcdUSB: Int?,
                         edidSupport: EDIDSupport, audioDeviceUID: String?) -> Set<DeviceWarning> {
        var result: Set<DeviceWarning> = []
        if wireFormats.isEmpty { result.insert(.unreadableDetails) }
        if !wireFormats.isEmpty, wireFormats.allSatisfy({ $0.codec == .mjpeg }) { result.insert(.compressedOnly) }
        if let linkSpeed, linkSpeed <= 480_000_000, let bcdUSB, bcdUSB >= 0x0210 { result.insert(.slowLink) }
        if case .experimental = edidSupport { result.insert(.experimentalEDID) }
        if audioDeviceUID == nil { result.insert(.noAudioDevice) }
        return result
    }

    struct Mode: Equatable {
        var width: Int
        var height: Int
        var pixelFormat: UInt32
        var frameRates: [Double]
    }

    /// One entry per frame rate, largest first, then fastest.
    static func formats(from modes: [Mode], frames: [UVCFrame]) -> [VideoFormat] {
        var seen: Set<String> = []
        var result: [VideoFormat] = []
        for mode in modes {
            for rate in mode.frameRates {
                let fps = (rate * 1000).rounded() / 1000
                let format = VideoFormat(width: mode.width, height: mode.height, frameRate: fps, pixelFormat: mode.pixelFormat,
                                         codec: codec(width: mode.width, height: mode.height, fps: fps,
                                                      pixelFormat: mode.pixelFormat, frames: frames))
                if seen.insert(format.id).inserted { result.append(format) }
            }
        }
        return result.sorted {
            ($0.width * $0.height, $0.frameRate, $1.pixelFormat) > ($1.width * $1.height, $1.frameRate, $0.pixelFormat)
        }
    }

    /// Which wire format macOS decodes into this mode. `.unknown` when more than one could be it.
    private static func codec(width: Int, height: Int, fps: Double, pixelFormat: UInt32, frames: [UVCFrame]) -> WireCodec {
        let matching = frames.filter { frame in
            frame.width == width && frame.height == height && frame.frameRates.contains { abs($0 - fps) < 0.5 }
        }
        let name = String(decoding: withUnsafeBytes(of: pixelFormat.bigEndian, Array.init), as: UTF8.self)
        // Packed 4:2:2 is passed through from the matching uncompressed format, not decoded into.
        let passthrough = ["yuvs": "YUY2", "2vuy": "UYVY"][name]
        if let passthrough, matching.contains(where: { $0.fourCC == passthrough }) { return .uncompressed }
        let codecs = Set(matching.filter { $0.fourCC != "YUY2" && $0.fourCC != "UYVY" }.map(\.codec))
        return codecs.count == 1 ? codecs.first! : .unknown
    }
}
