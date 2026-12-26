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
    /// A size measured earlier on this card, for a card whose content no longer shows it.
    func assumeSize(_ size: Int)
}

extension ImageTransport {
    public func assumeSize(_ size: Int) {}
}

public typealias ImageTransportFactory = @Sendable (DeviceDescriptor, EDIDMethod) throws -> any ImageTransport

public enum ImageTransports {
    public static let hardware: ImageTransportFactory = { device, method in
        guard let usb = device.usb else { throw EDIDWriteError.deviceNotFound }
        switch method {
        case .ms2109EEPROM: return try MS2109Transport(usb: usb)
        case .ms2130Flash: return try MS2130Transport(usb: usb)
        }
    }
}
