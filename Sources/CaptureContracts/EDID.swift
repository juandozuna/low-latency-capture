import Foundation

public enum EDIDAudioCapability: String, Sendable, Codable, CaseIterable { case stereo, pcm51, pcm71, dolbyDigital }
public enum EDIDPreset: String, Sendable, Codable, CaseIterable { case p1080at60, p1080at120, p1440at60, p2160at60 }

public struct EDIDChoice: Sendable, Equatable, Codable {
    public var preset: EDIDPreset
    public var audio: EDIDAudioCapability
    public init(preset: EDIDPreset = .p1080at60, audio: EDIDAudioCapability = .stereo) { self.preset = preset; self.audio = audio }
}

public struct EDIDIssue: Sendable, Equatable, Identifiable {
    public var message: String
    public var offset: Int
    public var isFatal: Bool
    public var id: String { "\(offset)-\(message)" }
    public init(message: String, offset: Int, isFatal: Bool) { self.message = message; self.offset = offset; self.isFatal = isFatal }
}

public struct EDIDSummary: Sendable, Equatable {
    public var name: String
    public var manufacturer: String
    /// Readable modes, preferred first, for example "1920 x 1080 at 60 Hz".
    public var modes: [String]
    /// For example "PCM, 8 channels, up to 192 kHz".
    public var audio: [String]
    public var supportsHDR10: Bool
    public var issues: [EDIDIssue]
    public init(name: String, manufacturer: String, modes: [String], audio: [String], supportsHDR10: Bool, issues: [EDIDIssue]) {
        self.name = name; self.manufacturer = manufacturer; self.modes = modes; self.audio = audio
        self.supportsHDR10 = supportsHDR10; self.issues = issues
    }
    public var isWritable: Bool { !issues.contains(where: \.isFatal) }
}

public struct ByteChange: Sendable, Equatable, Identifiable {
    public var offset: Int
    public var before: UInt8?
    public var after: UInt8?
    public var id: Int { offset }
    public init(offset: Int, before: UInt8?, after: UInt8?) { self.offset = offset; self.before = before; self.after = after }
}

public protocol EDIDCodec: Sendable {
    func summarize(_ data: Data) -> EDIDSummary
    func build(_ choice: EDIDChoice, name: String) throws -> Data
    func diff(_ before: Data, _ after: Data) -> [ByteChange]
}

public struct EDIDBackup: Sendable, Equatable, Identifiable, Codable {
    public var id: UUID
    public var date: Date
    public var deviceLabel: String
    /// Full EEPROM or flash image, not only the EDID.
    public var imageURL: URL
    public var sha256: String
    public var edid: Data
    public init(id: UUID = UUID(), date: Date, deviceLabel: String, imageURL: URL, sha256: String, edid: Data) {
        self.id = id; self.date = date; self.deviceLabel = deviceLabel; self.imageURL = imageURL; self.sha256 = sha256; self.edid = edid
    }
}

public enum EDIDWriteStep: String, Sendable, CaseIterable { case backup, review, confirm, writing, verified }

public enum EDIDWriteError: Error, Sendable, Equatable {
    case notSupported(String)
    case deviceNotFound
    case accessDenied
    /// Two reads in a row differed. Nothing was written.
    case unstableRead
    case backupFailed(String)
    case invalidEDID([EDIDIssue])
    /// The image layout is not one the app understands. Nothing was written.
    case unknownImage
    /// The card changed between backup and write. Nothing was written.
    case deviceChanged
    /// A write was attempted and the card does not hold the expected bytes.
    case verifyFailed(restore: EDIDBackup)
    /// The typed confirmation was missing for an experimental write. Nothing was written.
    case confirmationRequired
    case transport(String)
}

public protocol EDIDService: AnyObject, Sendable {
    /// Off by default. Experimental methods need it on as well as the typed confirmation.
    var allowsExperimentalWrites: Bool { get set }
    func currentEDID(of device: DeviceDescriptor) async throws -> Data
    func backups(for device: DeviceDescriptor) async -> [EDIDBackup]
    /// Backup files that exist but can't be used.
    func damagedBackupFiles() async -> [URL]
    func backUp(_ device: DeviceDescriptor) async throws -> EDIDBackup
    /// `typedConfirmation` must equal "WRITE" for experimental methods, enforced here as well as in the interface.
    func write(_ edid: Data, to device: DeviceDescriptor, typedConfirmation: String?, progress: @escaping @Sendable (Double) -> Void) async throws
    func restore(_ backup: EDIDBackup, to device: DeviceDescriptor, typedConfirmation: String?, progress: @escaping @Sendable (Double) -> Void) async throws
}
