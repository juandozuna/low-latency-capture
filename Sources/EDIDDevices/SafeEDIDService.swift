import CaptureContracts
import Foundation
import os

/// Every write goes: two matching reads, saved and re-read backup, validation, re-check, write, two reads back.
/// A flash card is not touched at all, not even read, while experimental writes are off.
public final class SafeEDIDService: EDIDService {
    private let engine: Engine
    private let experimental = OSAllocatedUnfairLock(initialState: false)

    public var allowsExperimentalWrites: Bool {
        get { experimental.withLock { $0 } }
        set { experimental.withLock { $0 = newValue } }
    }

    public init(backupDirectory: URL? = nil, makeTransport: @escaping ImageTransportFactory = ImageTransports.hardware) {
        engine = Engine(store: BackupStore(directory: backupDirectory ?? BackupStore.defaultDirectory),
                        makeTransport: makeTransport)
    }

    public func currentEDID(of device: DeviceDescriptor) async throws -> Data {
        try await engine.currentEDID(of: device, allowExperimental: allowsExperimentalWrites)
    }

    public func backups(for device: DeviceDescriptor) async -> [EDIDBackup] {
        await engine.backups(for: device)
    }

    /// Files in the backup folder that could not be used, or the folder itself if it cannot be listed.
    public func damagedBackupFiles() async -> [URL] {
        await engine.damagedBackupFiles()
    }

    public func backUp(_ device: DeviceDescriptor) async throws -> EDIDBackup {
        try await engine.backUp(device, allowExperimental: allowsExperimentalWrites)
    }

    public func write(_ edid: Data, to device: DeviceDescriptor, typedConfirmation: String?,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        try await engine.write(edid, to: device, typedConfirmation: typedConfirmation,
                               allowExperimental: allowsExperimentalWrites, progress: progress)
    }

    public func restore(_ backup: EDIDBackup, to device: DeviceDescriptor, typedConfirmation: String?,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        try await engine.restore(backup, to: device, typedConfirmation: typedConfirmation,
                                 allowExperimental: allowsExperimentalWrites, progress: progress)
    }
}

private struct Progress {
    let report: (Double) -> Void
    private var last = 0.0

    init(_ report: @escaping (Double) -> Void) { self.report = report }

    mutating func set(_ value: Double) {
        let value = min(1, max(last, value))
        last = value
        report(value)
    }

    /// Runs a transport call that fills the given part of the bar.
    mutating func span<T>(_ range: ClosedRange<Double>, _ body: ((Double) -> Void) throws -> T) rethrows -> T {
        let result = try body { set(range.lowerBound + (range.upperBound - range.lowerBound) * $0) }
        set(range.upperBound)
        return result
    }
}

/// Runs on its own serial queue and never suspends inside an operation, so operations cannot overlap
/// and blocking USB calls stay off the cooperative pool.
private actor Engine {
    private let queue = DispatchSerialQueue(label: "EDIDDevices.SafeEDIDService", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let store: BackupStore
    private let makeTransport: ImageTransportFactory
    /// The handle to a flash card whose write failed. It stays open for the restore.
    private var stranded: (any ImageTransport)?
    private static let log = Logger(subsystem: "LowLatencyCapture", category: "EDIDWrite")

    init(store: BackupStore, makeTransport: @escaping ImageTransportFactory) {
        self.store = store
        self.makeTransport = makeTransport
    }

    // MARK: Operations

    func currentEDID(of device: DeviceDescriptor, allowExperimental: Bool) throws -> Data {
        let method = try readableMethod(device, allowExperimental)
        return try using(device, method) { transport in
            var progress = Progress { _ in }
            let image = try stableRead(transport, &progress, 0...1)
            let card = CardImage(method: method)
            try card.validate(image)
            return image.subdata(in: try card.edidRange(in: image))
        }
    }

    func backups(for device: DeviceDescriptor) -> [EDIDBackup] {
        guard let (method, _) = try? support(of: device), let usb = device.usb else { return [] }  // no method, no backups
        return store.list().backups.filter { $0.0.matches(usb, method) }.map(\.1)
    }

    func damagedBackupFiles() -> [URL] { store.list().damaged }

    func backUp(_ device: DeviceDescriptor, allowExperimental: Bool) throws -> EDIDBackup {
        let method = try readableMethod(device, allowExperimental)
        return try using(device, method) { transport in
            var progress = Progress { _ in }
            return try save(try stableRead(transport, &progress, 0...1), of: device, transport)
        }
    }

    func write(_ edid: Data, to device: DeviceDescriptor, typedConfirmation: String?, allowExperimental: Bool,
               progress report: @escaping @Sendable (Double) -> Void) throws {
        let method = try writableMethod(device, typedConfirmation, allowExperimental)
        try Task.checkCancellation()
        try using(device, method) { transport in
            var progress = Progress(report)
            let current = try stableRead(transport, &progress, 0...0.2)
            let backup = try save(current, of: device, transport)

            let card = CardImage(method: method)
            try CardImage.validateEDID(edid)
            try card.validate(current)
            let new = try card.replacingEDID(in: current, with: edid)

            try commit(new, over: current, restoring: backup, transport, &progress)
        }
    }

    func restore(_ backup: EDIDBackup, to device: DeviceDescriptor, typedConfirmation: String?, allowExperimental: Bool,
                 progress report: @escaping @Sendable (Double) -> Void) throws {
        let method = try writableMethod(device, typedConfirmation, allowExperimental)
        try Task.checkCancellation()
        let saved = try store.load(backup)
        guard let usb = device.usb, saved.metadata.matches(usb, method) else {
            throw EDIDWriteError.notSupported("This backup was made from a different kind of card")
        }
        // Only the image layout is checked. The EDID inside is what the card shipped with, and
        // refusing it over a quirk would leave no way back.
        try CardImage(method: method).validate(saved.image)

        try using(device, method) { transport in
            // A backup covers the whole flash, so its length is the size measured on the card in that port.
            if saved.metadata.locationID == usb.locationID { transport.assumeSize(saved.image.count) }
            var progress = Progress(report)
            // The card's present content may be damaged by a failed write, so it is not validated.
            let current = try stableRead(transport, &progress, 0...0.2)
            _ = try save(current, of: device, transport)

            try commit(saved.image, over: current, restoring: saved.backup, transport, &progress)
        }
    }

    // MARK: Steps

    /// `current` must already be backed up.
    private func commit(_ new: Data, over current: Data, restoring backup: EDIDBackup,
                        _ transport: any ImageTransport, _ progress: inout Progress) throws {
        guard try progress.span(0.2...0.3, transport.readImage) == current else { throw EDIDWriteError.deviceChanged }
        guard new != current else {
            stranded = nil
            return progress.set(1)
        }
        try Task.checkCancellation()

        // Quitting or sleeping halfway through would leave a half-written card.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Writing to the capture card")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        switch transport.identity.method {
        case .ms2109EEPROM:
            // As the reference tool does: prove the write path with the bytes the card already holds.
            try verifying(backup) {
                try progress.span(0.3...0.5) { try transport.writeImage(current, progress: $0) }
                guard try progress.span(0.5...0.6, transport.readImage) == current else {
                    throw EDIDWriteError.verifyFailed(restore: backup)
                }
            }
            // The card was just verified unchanged, so stopping here is safe.
            try Task.checkCancellation()
            try verifying(backup) { try writeAndVerify(new, transport, &progress, 0.6...0.99) }
        case .ms2130Flash:
            // No proof write: it would erase the whole firmware once more than needed.
            do {
                try writeAndVerify(new, transport, &progress, 0.3...0.85)
            } catch {
                Self.log.error("Flash write failed, trying once more: \(String(describing: error), privacy: .public)")
                // The firmware still runs from memory only while the card has power, so retry at once.
                do {
                    try writeAndVerify(new, transport, &progress, 0.85...0.99)
                } catch {
                    Self.log.error("Flash write failed again: \(String(describing: error), privacy: .public)")
                    stranded = transport
                    throw EDIDWriteError.verifyFailed(restore: backup)
                }
            }
        }
        stranded = nil
        progress.set(1)
    }

    /// Writes, then reads back twice.
    private func writeAndVerify(_ image: Data, _ transport: any ImageTransport, _ progress: inout Progress,
                                _ range: ClosedRange<Double>) throws {
        let step = (range.upperBound - range.lowerBound) / 4
        let written = range.lowerBound + 2 * step
        try progress.span(range.lowerBound...written) { try transport.writeImage(image, progress: $0) }
        let first = try progress.span(written...written + step, transport.readImage)
        let second = try progress.span(written + step...range.upperBound, transport.readImage)
        guard first == image, second == image else {
            throw EDIDWriteError.transport("The card does not hold what was written")
        }
    }

    /// Once a write has started, every failure means the card may not hold what it should.
    private func verifying(_ backup: EDIDBackup, _ body: () throws -> Void) throws {
        do { try body() } catch { throw EDIDWriteError.verifyFailed(restore: backup) }
    }

    private func stableRead(_ transport: any ImageTransport, _ progress: inout Progress,
                            _ range: ClosedRange<Double>) throws -> Data {
        let middle = (range.lowerBound + range.upperBound) / 2
        let first = try progress.span(range.lowerBound...middle, transport.readImage)
        let second = try progress.span(middle...range.upperBound, transport.readImage)
        guard first == second else { throw EDIDWriteError.unstableRead }
        return first
    }

    private func save(_ image: Data, of device: DeviceDescriptor, _ transport: any ImageTransport) throws -> EDIDBackup {
        let card = CardImage(method: transport.identity.method)
        var edid = Data()
        var label = "\(device.name) (\(transport.identity.usb.label))"
        // A damaged or unknown image is still worth keeping, just without an EDID.
        do {
            try card.validate(image)
            edid = image.subdata(in: try card.edidRange(in: image))
        } catch {
            label += ", unrecognised content"
        }
        return try store.save(image, label: label, edid: edid, identity: transport.identity)
    }

    // MARK: Gates

    private func support(of device: DeviceDescriptor) throws -> (EDIDMethod, experimental: Bool) {
        let method: EDIDMethod
        var experimental = false
        switch device.edidSupport {
        case .readOnly(let reason): throw EDIDWriteError.notSupported(reason)
        case .managedByEncoder: throw EDIDWriteError.notSupported("The encoder manages its own EDID")
        case .writable(let m): method = m
        case .experimental(let m, _): (method, experimental) = (m, true)
        }
        guard let usb = device.usb else { throw EDIDWriteError.deviceNotFound }
        let known: Bool
        switch method {
        case .ms2109EEPROM: known = usb.vendorID == 0x534d && usb.productID == 0x2109
        case .ms2130Flash: known = (usb.vendorID == 0x345f || usb.vendorID == 0x534d) && usb.productID == 0x2130
        }
        guard known else { throw EDIDWriteError.notSupported("\(usb.label) is not a card this method is known to work on") }
        // MS2130 writes are experimental whatever the descriptor says.
        return (method, experimental || method == .ms2130Flash)
    }

    /// Reading a flash card already reconfigures its pins, so it needs the switch too.
    private func readableMethod(_ device: DeviceDescriptor, _ allowExperimental: Bool) throws -> EDIDMethod {
        let method = try support(of: device).0
        guard method != .ms2130Flash || allowExperimental else { throw Self.turnedOff }
        return method
    }

    private static let turnedOff = EDIDWriteError.notSupported("Experimental EDID writing is turned off")

    private func writableMethod(_ device: DeviceDescriptor, _ confirmation: String?, _ allowExperimental: Bool) throws -> EDIDMethod {
        let (method, experimental) = try support(of: device)
        if experimental {
            guard allowExperimental else { throw Self.turnedOff }
            guard confirmation == "WRITE" else { throw EDIDWriteError.confirmationRequired }
        }
        return method
    }

    private func using<T>(_ device: DeviceDescriptor, _ method: EDIDMethod,
                          _ body: (any ImageTransport) throws -> T) throws -> T {
        let transport = try open(device, method)
        do {
            return try body(transport)
        } catch {
            // A held handle that stops answering is probably stale, so the next try opens a new one.
            if stranded === transport, Self.isLostContact(error) { stranded = nil }
            throw error
        }
    }

    private static func isLostContact(_ error: any Error) -> Bool {
        switch error as? EDIDWriteError {
        case .deviceNotFound, .transport: true
        default: false
        }
    }

    private func open(_ device: DeviceDescriptor, _ method: EDIDMethod) throws -> any ImageTransport {
        if let stranded, stranded.identity.usb == device.usb, stranded.identity.method == method { return stranded }
        let transport = try makeTransport(device, method)
        // Never act on any card but the one that was asked for.
        guard let usb = device.usb, transport.identity == ImageTransportIdentity(usb: usb, method: method) else {
            throw EDIDWriteError.deviceNotFound
        }
        return transport
    }
}
