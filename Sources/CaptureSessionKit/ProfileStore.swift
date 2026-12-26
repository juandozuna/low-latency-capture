import CaptureContracts
import Foundation

/// What the app remembers about one card.
public struct DeviceRecord: Codable, Sendable, Equatable {
    public var video = VideoSettings()
    public var audio = AudioSettings()
    public var profiles: [DeviceProfile] = []
    public var activeProfileID: UUID?
    public init() {}
}

public enum ProfileStoreError: Error { case unreadable, damaged }

/// Settings per device, in one JSON file.
@MainActor public final class ProfileStore {
    private struct Contents: Codable { var lastDevice: String?; var records: [String: DeviceRecord] = [:] }

    private let url: URL
    private var contents = Contents()
    /// Set when an existing file could not be read. Writing would wipe settings that may be fine.
    private var isLocked = false

    public init(url: URL) { self.url = url }

    /// A missing file is a normal first launch. A damaged one is moved aside, never overwritten.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            isLocked = true
            throw ProfileStoreError.unreadable
        }
        do { contents = try JSONDecoder().decode(Contents.self, from: data) } catch {
            let aside = url.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
            do { try FileManager.default.moveItem(at: url, to: aside) } catch {
                isLocked = true
                throw ProfileStoreError.unreadable
            }
            throw ProfileStoreError.damaged
        }
    }

    public var lastDevice: String? { contents.lastDevice }
    public func record(for key: String) -> DeviceRecord { contents.records[key] ?? DeviceRecord() }

    public func save(_ record: DeviceRecord, for key: String) throws {
        contents.records[key] = record
        contents.lastDevice = key
        guard !isLocked else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(contents).write(to: url, options: .atomic)
    }
}

extension DeviceDescriptor {
    /// Stays the same when a USB card moves to another port, unlike `id`.
    public var settingsKey: String { usb.map { "usb:\($0.label):\(name)" } ?? "\(kind.rawValue):\(name)" }
}
