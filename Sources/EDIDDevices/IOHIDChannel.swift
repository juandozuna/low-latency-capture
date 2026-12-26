import CaptureContracts
import Foundation
import IOKit
import IOKit.hid

/// The HID interface of exactly one card: vendor, product and USB location must all match.
final class IOHIDChannel: HIDFeatureChannel {
    private let manager: IOHIDManager
    private let device: IOHIDDevice

    init(usb: USBIdentity) throws {
        let wanted: [String: Int] = [
            kIOHIDVendorIDKey: Int(usb.vendorID),
            kIOHIDProductIDKey: Int(usb.productID),
            kIOHIDLocationIDKey: Int(usb.locationID),
        ]
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, wanted as CFDictionary)
        let found = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).filter { candidate in
            wanted.allSatisfy { key, value in
                (IOHIDDeviceGetProperty(candidate, key as CFString) as? Int) == value
            }
        }
        guard let match = found.first else { throw EDIDWriteError.deviceNotFound }
        guard found.count == 1 else {
            throw EDIDWriteError.transport("\(found.count) HID interfaces match this card, so none was opened")
        }
        device = match
        try Self.check(IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)))
    }

    deinit {
        // Nothing is lost if closing a removed device fails.
        _ = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func send(_ report: [UInt8]) throws {
        try Self.check(IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0, report, report.count))
    }

    func receive() throws -> [UInt8] {
        var report = [UInt8](repeating: 0, count: MS2109Transport.reportSize)
        var length = CFIndex(report.count)
        try Self.check(IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0, &report, &length))
        return Array(report.prefix(length))
    }

    private static func check(_ result: IOReturn) throws {
        switch result {
        case kIOReturnSuccess: return
        case kIOReturnNoDevice, kIOReturnNotAttached, kIOReturnNotResponding: throw EDIDWriteError.deviceNotFound
        case kIOReturnNotPermitted, kIOReturnNotPrivileged, kIOReturnExclusiveAccess: throw EDIDWriteError.accessDenied
        default:
            throw EDIDWriteError.transport(String(format: "USB HID error 0x%08x", UInt32(bitPattern: result)))
        }
    }
}
