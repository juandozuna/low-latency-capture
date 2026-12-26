import CoreMedia
import Foundation

public struct DeviceID: Hashable, Sendable, Codable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public enum DeviceKind: String, Sendable, Codable { case usb, ndi }

public struct USBIdentity: Hashable, Sendable, Codable {
    public var vendorID: UInt16
    public var productID: UInt16
    public var locationID: UInt32
    public init(vendorID: UInt16, productID: UInt16, locationID: UInt32) {
        self.vendorID = vendorID; self.productID = productID; self.locationID = locationID
    }
    /// For example "eba4:7588".
    public var label: String { String(format: "%04x:%04x", vendorID, productID) }
}

/// What really travels over the cable, read from USB descriptors rather than from what macOS decodes it to.
public enum WireCodec: String, Sendable, Codable, Hashable { case mjpeg, uncompressed, h264, hevc, ndi, unknown }

public struct WireFormat: Hashable, Sendable, Codable {
    public var codec: WireCodec
    public var width: Int
    public var height: Int
    public var frameRates: [Double]
    public init(codec: WireCodec, width: Int, height: Int, frameRates: [Double]) {
        self.codec = codec; self.width = width; self.height = height; self.frameRates = frameRates
    }
}

/// A mode the user can choose.
public struct VideoFormat: Hashable, Sendable, Codable, Identifiable {
    public var width: Int
    public var height: Int
    public var frameRate: Double
    /// CoreVideo pixel format macOS delivers, for example 420v.
    public var pixelFormat: UInt32
    public var codec: WireCodec
    public init(width: Int, height: Int, frameRate: Double, pixelFormat: UInt32, codec: WireCodec) {
        self.width = width; self.height = height; self.frameRate = frameRate; self.pixelFormat = pixelFormat; self.codec = codec
    }
    public var id: String { "\(width)x\(height)@\(frameRate)/\(pixelFormat)/\(codec.rawValue)" }
    /// For example "1080p60".
    public var shortName: String { "\(height)p\(Int(frameRate.rounded()))" }
}

public enum EDIDMethod: String, Sendable, Codable, Hashable { case ms2109EEPROM, ms2130Flash }

public enum EDIDSupport: Sendable, Equatable {
    case readOnly(reason: String)
    case writable(EDIDMethod)
    case experimental(EDIDMethod, risk: String)
    /// NDI encoders own their EDID. The URL is their web page when they announce one.
    case managedByEncoder(URL?)
}

public enum DeviceWarning: Hashable, Sendable {
    /// A USB 3 device running at USB 2 speed. Only raised when descriptors show it can do better.
    case slowLink
    /// The card only sends MJPEG.
    case compressedOnly
    case experimentalEDID
    case noAudioDevice
    /// The USB descriptors could not be read, so the wire format and link are unknown.
    case unreadableDetails
}

public struct DeviceDescriptor: Identifiable, Sendable, Equatable {
    public var id: DeviceID
    public var kind: DeviceKind
    public var name: String
    public var usb: USBIdentity?
    /// Bits per second. Nil for network devices.
    public var linkSpeed: UInt64?
    public var wireFormats: [WireFormat]
    public var formats: [VideoFormat]
    /// Core Audio device UID of the matching HDMI audio input.
    public var audioDeviceUID: String?
    public var audioInputChannels: Int
    public var edidSupport: EDIDSupport
    public var warnings: Set<DeviceWarning>

    public init(id: DeviceID, kind: DeviceKind, name: String, usb: USBIdentity? = nil, linkSpeed: UInt64? = nil,
                wireFormats: [WireFormat] = [], formats: [VideoFormat] = [], audioDeviceUID: String? = nil,
                audioInputChannels: Int = 0, edidSupport: EDIDSupport, warnings: Set<DeviceWarning> = []) {
        self.id = id; self.kind = kind; self.name = name; self.usb = usb; self.linkSpeed = linkSpeed
        self.wireFormats = wireFormats; self.formats = formats; self.audioDeviceUID = audioDeviceUID
        self.audioInputChannels = audioInputChannels; self.edidSupport = edidSupport; self.warnings = warnings
    }
}

/// Lists devices and reports hot-plug changes.
public protocol DeviceCatalog: AnyObject, Sendable {
    /// Emits the full list at once, then again on every change.
    func devices() -> AsyncStream<[DeviceDescriptor]>
    func rescan() async
}
