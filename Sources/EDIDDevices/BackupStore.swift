import CaptureContracts
import CryptoKit
import Foundation
import os

/// Backups on disk: "<id>.bin" holds the image, "<id>.json" describes it.
struct BackupStore {
    struct Metadata: Codable {
        var id: UUID
        var date: Date
        var deviceLabel: String
        var sha256: String
        var edid: Data
        var vendorID: UInt16
        var productID: UInt16
        var locationID: UInt32
        var method: EDIDMethod

        /// Same kind of chip. The location is left out so a backup survives moving to another port.
        func matches(_ usb: USBIdentity, _ method: EDIDMethod) -> Bool {
            vendorID == usb.vendorID && productID == usb.productID && self.method == method
        }
    }

    let directory: URL
    private static let log = Logger(subsystem: "LowLatencyCapture", category: "EDIDBackups")

    static var defaultDirectory: URL {
        URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "LowLatencyCapture", directoryHint: .isDirectory)
            .appending(path: "EDID Backups", directoryHint: .isDirectory)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func imageURL(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).bin") }
    private func metadataURL(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }

    private func backup(_ metadata: Metadata) -> EDIDBackup {
        EDIDBackup(id: metadata.id, date: metadata.date, deviceLabel: metadata.deviceLabel,
                   imageURL: imageURL(metadata.id), sha256: metadata.sha256, edid: metadata.edid)
    }

    /// Writes the image and its description, then reads both back from disk.
    func save(_ image: Data, label: String, edid: Data, identity: ImageTransportIdentity) throws -> EDIDBackup {
        let metadata = Metadata(id: UUID(), date: Date(), deviceLabel: label, sha256: Self.sha256(image), edid: edid,
                                vendorID: identity.usb.vendorID, productID: identity.usb.productID,
                                locationID: identity.usb.locationID, method: identity.method)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try writeDurably(image, to: imageURL(metadata.id))
            try writeDurably(JSONEncoder().encode(metadata), to: metadataURL(metadata.id))
            let (stored, bytes) = try read(metadataURL(metadata.id))
            guard bytes == image, stored.sha256 == metadata.sha256 else {
                throw EDIDWriteError.backupFailed("The saved backup does not read back the same")
            }
        } catch let error as EDIDWriteError {
            throw error
        } catch {
            throw EDIDWriteError.backupFailed(error.localizedDescription)
        }
        return backup(metadata)
    }

    private func writeDurably(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: url)
        try handle.synchronize()
        try handle.close()
    }

    /// Throws unless the image is present and has the recorded hash.
    private func read(_ metadataFile: URL) throws -> (Metadata, Data) {
        let metadata = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: metadataFile))
        guard metadataFile.lastPathComponent == metadataURL(metadata.id).lastPathComponent else {
            throw EDIDWriteError.backupFailed("The backup description has the wrong name")
        }
        let image = try Data(contentsOf: imageURL(metadata.id))
        guard Self.sha256(image) == metadata.sha256 else {
            throw EDIDWriteError.backupFailed("The backup file is damaged: its checksum does not match")
        }
        return (metadata, image)
    }

    /// Loads the file the service saved, whatever URL the caller's value points to.
    func load(_ backup: EDIDBackup) throws -> (metadata: Metadata, image: Data, backup: EDIDBackup) {
        do {
            let (metadata, image) = try read(metadataURL(backup.id))
            guard metadata.sha256 == backup.sha256 else {
                throw EDIDWriteError.backupFailed("The backup on disk is not the one that was chosen")
            }
            return (metadata, image, self.backup(metadata))
        } catch let error as EDIDWriteError {
            throw error
        } catch {
            throw EDIDWriteError.backupFailed(error.localizedDescription)
        }
    }

    /// Every readable backup, newest first, and the files that could not be used.
    func list() -> (backups: [(Metadata, EDIDBackup)], damaged: [URL]) {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([], [])
        } catch {
            Self.log.error("Cannot list backups: \(error.localizedDescription, privacy: .public)")
            return ([], [directory])
        }
        var backups: [(Metadata, EDIDBackup)] = []
        var damaged: [URL] = []
        for file in files where file.pathExtension == "json" {
            do {
                let metadata = try read(file).0
                backups.append((metadata, backup(metadata)))
            } catch {
                Self.log.error("Damaged backup \(file.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                damaged.append(file)
            }
        }
        return (backups.sorted { $0.0.date > $1.0.date }, damaged)
    }
}
