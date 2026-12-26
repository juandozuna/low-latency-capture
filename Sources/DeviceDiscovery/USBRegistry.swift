import CaptureContracts
import Foundation
import IOKit
import IOKit.usb
import os

private let log = Logger(subsystem: "DeviceDiscovery", category: "usb")

/// What IOKit says about one USB device. Nothing here opens the device or sends it a request.
struct USBDeviceInfo {
    var usb: USBIdentity
    var serial: String?
    var linkSpeed: UInt64?
    var bcdUSB: Int?
}

enum USBRegistry {
    static func devices() -> [(info: USBDeviceInfo, service: IOService)] {
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator)
        guard status == KERN_SUCCESS else {
            log.error("USB device lookup failed: \(status)")
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [(USBDeviceInfo, IOService)] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            let service = IOService(entry)
            func number(_ key: String) -> NSNumber? { service.property(key) as? NSNumber }
            guard let vendor = number("idVendor"), let product = number("idProduct"), let location = number("locationID") else { continue }
            let info = USBDeviceInfo(
                usb: USBIdentity(vendorID: vendor.uint16Value, productID: product.uint16Value, locationID: location.uint32Value),
                serial: service.property("USB Serial Number") as? String,
                linkSpeed: number("UsbLinkSpeed")?.uint64Value,
                bcdUSB: number("bcdUSB")?.intValue)
            result.append((info, service))
        }
        return result
    }
}

/// Owns an IOKit object reference.
final class IOService {
    private let entry: io_service_t
    init(_ entry: io_service_t) { self.entry = entry }
    deinit { IOObjectRelease(entry) }

    func property(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// The cached configuration descriptor, read without opening the device. Nil if IOKit refuses.
    func configurationDescriptor() -> [UInt8]? {
        // The IOKit UUID macros are not imported into Swift.
        let userClientType = CFUUIDGetConstantUUIDWithBytes(nil, 0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xD4,
                                                            0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)
        let plugInType = CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
                                                        0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)
        let interface182 = CFUUIDGetConstantUUIDWithBytes(nil, 0x15, 0x2f, 0xc4, 0x96, 0x48, 0x91, 0x11, 0xD5,
                                                          0x9d, 0x52, 0x00, 0x0a, 0x27, 0x80, 0x1e, 0x86)

        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let status = IOCreatePlugInInterfaceForService(entry, userClientType, plugInType, &plugIn, &score)
        guard status == KERN_SUCCESS, let plugIn, let table = plugIn.pointee else {
            log.error("USB plug-in failed: \(status)")
            return nil
        }
        defer { IODestroyPlugInInterface(plugIn) }

        var raw: UnsafeMutableRawPointer?
        let result = table.pointee.QueryInterface(plugIn, CFUUIDGetUUIDBytes(interface182), &raw)
        guard result == S_OK, let raw else {
            log.error("USB device interface unavailable: \(result)")
            return nil
        }
        let device = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface182>?.self)
        guard let functions = device.pointee?.pointee else { return nil }
        defer { _ = functions.Release(raw) }

        let current = (property("kUSBCurrentConfiguration") as? NSNumber)?.uint8Value
        var count: UInt8 = 0
        guard functions.GetNumberOfConfigurations(raw, &count) == kIOReturnSuccess else { return nil }
        for index in 0..<count {
            var pointer: IOUSBConfigurationDescriptorPtr?
            guard functions.GetConfigurationDescriptorPtr(raw, index, &pointer) == kIOReturnSuccess, let pointer else { continue }
            let header = UnsafeRawPointer(pointer)
            // Offsets 2 and 5 are wTotalLength (little endian) and bConfigurationValue.
            let total = Int(header.load(fromByteOffset: 2, as: UInt8.self)) | Int(header.load(fromByteOffset: 3, as: UInt8.self)) << 8
            guard total >= 9, current == nil || header.load(fromByteOffset: 5, as: UInt8.self) == current else { continue }
            return Array(UnsafeRawBufferPointer(start: header, count: total))
        }
        log.error("No usable USB configuration descriptor")
        return nil
    }
}
