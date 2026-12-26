import CaptureContracts
import Foundation

public struct ImageTransportIdentity: Sendable, Equatable {
    public var usb: USBIdentity
    public var method: EDIDMethod
    public init(usb: USBIdentity, method: EDIDMethod) { self.usb = usb; self.method = method }
}

/// The full EEPROM or flash image of one physical card. Calls block and are not cancellable,
/// so a write cannot be interrupted between its first and last byte.
public protocol ImageTransport: AnyObject {
    var identity: ImageTransportIdentity { get }
    func readImage(progress: (Double) -> Void) throws -> Data
    func writeImage(_ image: Data, progress: (Double) -> Void) throws
}

public typealias ImageTransportFactory = @Sendable (DeviceDescriptor, EDIDMethod) throws -> any ImageTransport

public enum ImageTransports {
    public static let ms2130Unsupported =
        "MS2130 cards are not supported yet. Writing erases the card's whole firmware flash, the known method "
        + "cannot tell how large that flash is or reliably identify the chip, and a failed write may not be recoverable."

    public static let hardware: ImageTransportFactory = { device, method in
        guard let usb = device.usb else { throw EDIDWriteError.deviceNotFound }
        switch method {
        case .ms2109EEPROM: return try MS2109Transport(usb: usb)
        case .ms2130Flash: throw EDIDWriteError.notSupported(ms2130Unsupported)
        }
    }
}
