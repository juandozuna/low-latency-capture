import CaptureContracts
import Foundation
import Observation

public enum EDIDCurrentState: Equatable {
    case none
    case loading
    case loaded(data: Data, summary: EDIDSummary)
    case failed(String)
}

public enum EDIDActivity: Equatable {
    case idle
    case backingUp
    case writing(progress: Double)
}

/// The EDID the user is building or has imported, with its check results.
public struct EDIDProposal: Equatable {
    public var data: Data
    public var fileName: String?
    public var summary: EDIDSummary
    /// Nil when the current EDID could not be read, so there is nothing to compare with.
    public var changes: [ByteChange]?
}

/// Result of the last write or restore. Survives device changes until dismissed.
public struct EDIDWriteReport: Equatable {
    public var deviceID: DeviceID
    public var deviceName: String
    public var isRestore: Bool
    public var succeeded: Bool
    public var message: String
    public var restore: EDIDBackup?
    /// The card's firmware may be damaged, and only stays restorable while it has power.
    public var keepPlugged = false
}

@MainActor @Observable public final class EDIDWorkshopModel {
    public private(set) var device: DeviceDescriptor?
    public private(set) var current: EDIDCurrentState = .none
    public private(set) var backups: [EDIDBackup] = []
    /// Names of backup files that can't be read or restored.
    public private(set) var damagedBackups: [String] = []
    public private(set) var choice = EDIDChoice()
    public private(set) var proposal: EDIDProposal?
    public private(set) var proposalError: String?
    public private(set) var step: EDIDWriteStep = .backup
    public private(set) var activity: EDIDActivity = .idle
    public private(set) var report: EDIDWriteReport?
    /// Set when the confirm step is about restoring instead of writing the proposal.
    public private(set) var restoreCandidate: EDIDBackup?
    /// A backup failure. Nothing has been written when this is set.
    public private(set) var problem: String?
    /// Import or export failure.
    public var fileMessage: String?
    public var typedConfirmation = ""
    /// Drives the service's switch. Off at launch and after every device change.
    public var experimentalEnabled = false {
        didSet {
            guard experimentalEnabled != oldValue else { return }
            service.allowsExperimentalWrites = experimentalEnabled
            // A flash card is only read while this is on.
            if isFlashCard, activity == .idle { startLoading() }
        }
    }
    /// The card was unplugged or switched while a write was running.
    public private(set) var deviceChangedDuringWrite = false

    @ObservationIgnored private let service: any EDIDService
    @ObservationIgnored private let codec: any EDIDCodec
    @ObservationIgnored private var imported: (name: String, data: Data)?
    /// A card left in an unknown state by a failed flash write.
    @ObservationIgnored private var damagedCard: (id: DeviceID, backup: EDIDBackup)?
    /// The report set aside while its restore is being confirmed.
    @ObservationIgnored private var heldReport: EDIDWriteReport?
    @ObservationIgnored private var lastBackup: EDIDBackup?
    @ObservationIgnored private var pendingDevice: DeviceDescriptor??
    /// Bumped on every device change so late results are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadID = 0
    @ObservationIgnored private var writeID = 0
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    public init(service: any EDIDService, codec: any EDIDCodec) {
        self.service = service
        self.codec = codec
        service.allowsExperimentalWrites = false
        rebuildProposal()
    }

    // MARK: Derived state

    public var isWriting: Bool { if case .writing = activity { true } else { false } }
    public var canClose: Bool { !isWriting }

    /// Card with a write method, whether or not it is enabled.
    public var hasWriteMethod: Bool {
        switch device?.edidSupport {
        case .writable, .experimental: true
        default: false
        }
    }

    public var experimentalRisk: String? {
        if case .experimental(_, let risk) = device?.edidSupport { risk } else { nil }
    }

    public var isFlashCard: Bool {
        switch device?.edidSupport {
        case .writable(.ms2130Flash), .experimental(.ms2130Flash, _): true
        default: false
        }
    }

    public var writeAllowed: Bool {
        hasWriteMethod && (experimentalRisk == nil || experimentalEnabled)
    }

    public var displayedStep: EDIDWriteStep { report == nil ? step : .verified }

    public var canChangeProposal: Bool {
        activity == .idle && report == nil && (step == .backup || step == .review)
    }

    public var canBackUp: Bool { writeAllowed && activity == .idle && report == nil && step == .backup }

    public var canContinue: Bool {
        guard writeAllowed, activity == .idle, report == nil, step == .review,
              let proposal, proposal.summary.isWritable, let changes = proposal.changes else { return false }
        return !changes.isEmpty
    }

    public var confirmationSatisfied: Bool { experimentalRisk == nil || typedConfirmation == "WRITE" }

    public var canWrite: Bool {
        guard writeAllowed, activity == .idle, report == nil, step == .confirm, confirmationSatisfied else { return false }
        return restoreCandidate != nil || proposal?.summary.isWritable == true
    }

    public var canRestore: Bool { writeAllowed && activity == .idle }

    /// False when the report belongs to a card that is not the connected one.
    public var canRestoreFromReport: Bool { canRestore && report?.restore != nil && report?.deviceID == device?.id }

    public var capabilityWarnings: [String] {
        guard let device, device.kind == .usb else { return [] }
        if proposal?.fileName != nil { return EDIDText.importedWarnings(device: device) }
        return EDIDText.capabilityWarnings(choice, device: device)
    }

    // MARK: Device

    public func setDevice(_ new: DeviceDescriptor?) {
        if isWriting {
            // The write owns the model until it returns.
            pendingDevice = .some(new)
            deviceChangedDuringWrite = !Self.sameCard(device, new)
            return
        }
        if Self.sameCard(device, new) {
            device = new
            return
        }
        device = nil
        experimentalEnabled = false
        device = new
        generation += 1
        resetFlow()
        backups = []
        lastBackup = nil
        imported = nil
        fileMessage = nil
        activity = .idle
        current = .none
        // A failure stays until dismissed. A success about another card would only get in the way.
        if let new, report?.succeeded == true, report?.deviceID != new.id { report = nil }
        rebuildProposal()
        startLoading()
    }

    private static func sameCard(_ a: DeviceDescriptor?, _ b: DeviceDescriptor?) -> Bool {
        a?.id == b?.id && a?.usb == b?.usb && a?.edidSupport == b?.edidSupport
    }

    public func reload() {
        guard activity == .idle else { return }
        startLoading()
    }

    private func startLoading() {
        loadID += 1
        guard let device, Self.canBeRead(device) else {
            current = .none
            loadTask = nil
            return
        }
        current = .loading
        let id = loadID, gen = generation
        let locked = isFlashCard && !experimentalEnabled
        loadTask = Task { [service] in
            let list = await service.backups(for: device)
            guard gen == generation else { return }
            backups = Self.newestFirst(list)
            damagedBackups = await service.damagedBackupFiles().map(\.lastPathComponent)
            guard gen == generation else { return }
            let result: EDIDCurrentState
            if locked {
                result = .failed(EDIDText.locked)
            } else {
                do {
                    let data = try await service.currentEDID(of: device)
                    result = .loaded(data: data, summary: codec.summarize(data))
                } catch {
                    result = .failed(EDIDText.message(for: error, during: .read))
                }
            }
            guard gen == generation, id == loadID else { return }
            current = result
            rebuildProposal()
        }
    }

    /// Read-only cards and encoders give no way to read the EDID either. The view already says why.
    private static func canBeRead(_ device: DeviceDescriptor) -> Bool {
        switch device.edidSupport {
        case .writable, .experimental: true
        case .readOnly, .managedByEncoder: false
        }
    }

    private static func newestFirst(_ list: [EDIDBackup]) -> [EDIDBackup] { list.sorted { $0.date > $1.date } }

    // MARK: Proposal

    public func choose(_ new: EDIDChoice) {
        guard canChangeProposal else { return }
        choice = new
        imported = nil
        fileMessage = nil
        rebuildProposal()
    }

    public func usePreset() { choose(choice) }

    public func importEDID(_ data: Data, name: String) {
        guard canChangeProposal else { return }
        // 256 blocks of 128 bytes is the largest EDID there is.
        guard !data.isEmpty, data.count <= 32_768 else {
            fileMessage = "\(name) is not an EDID file: it holds \(data.count) bytes. Choose a .bin file of 128 to 32768 bytes."
            return
        }
        fileMessage = nil
        imported = (name, data)
        rebuildProposal()
    }

    public func importEDID(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 32_768 else {
                fileMessage = "\(url.lastPathComponent) is too large to be an EDID file. Choose a .bin file of at most 32768 bytes."
                return
            }
            importEDID(try Data(contentsOf: url), name: url.lastPathComponent)
        } catch {
            fileMessage = "Could not read \(url.lastPathComponent): \(error.localizedDescription) Choose another file."
        }
    }

    private func rebuildProposal() {
        proposalError = nil
        let data: Data
        if let imported {
            data = imported.data
        } else {
            do {
                data = try codec.build(choice, name: "Capture")
            } catch {
                proposal = nil
                proposalError = "This EDID could not be built: \(EDIDText.describe(error)) Choose another preset or import a file."
                return
            }
        }
        var changes: [ByteChange]?
        if case .loaded(let now, _) = current { changes = codec.diff(now, data) }
        proposal = EDIDProposal(data: data, fileName: imported?.name, summary: codec.summarize(data), changes: changes)
    }

    // MARK: Flow

    public func backUp() async {
        guard canBackUp, let device else { return }
        activity = .backingUp
        problem = nil
        let gen = generation
        do {
            let backup = try await service.backUp(device)
            let list = await service.backups(for: device)
            guard gen == generation else { return }
            lastBackup = backup
            backups = Self.newestFirst(list)
            // The backup is the freshest read, so compare against it. A pending load must not replace it.
            loadID += 1
            current = backup.edid.isEmpty
                ? .failed("The card was backed up, but its content has no EDID this app recognises, so it can't be changed.")
                : .loaded(data: backup.edid, summary: codec.summarize(backup.edid))
            rebuildProposal()
            step = .review
        } catch {
            guard gen == generation else { return }
            problem = EDIDText.message(for: error, during: .backup)
        }
        activity = .idle
    }

    public func continueToConfirm() {
        guard canContinue else { return }
        typedConfirmation = ""
        step = .confirm
    }

    public func requestRestore(_ backup: EDIDBackup) {
        guard canRestore else { return }
        if report?.keepPlugged == true { heldReport = report }
        report = nil
        problem = nil
        restoreCandidate = backup
        typedConfirmation = ""
        step = .confirm
    }

    public func cancelConfirm() {
        guard activity == .idle, step == .confirm else { return }
        restoreCandidate = nil
        typedConfirmation = ""
        step = lastBackup == nil ? .backup : .review
        if let heldReport {
            report = heldReport
            self.heldReport = nil
        }
    }

    /// Leaves a finished or failed write and starts again with a fresh backup.
    public func startOver() {
        guard activity == .idle else { return }
        resetFlow()
        report = nil
        lastBackup = nil
        startLoading()
    }

    private func resetFlow() {
        step = .backup
        restoreCandidate = nil
        typedConfirmation = ""
        problem = nil
        heldReport = nil
        deviceChangedDuringWrite = false
    }

    public func write() async {
        guard canWrite, let device else { return }
        let restore = restoreCandidate
        guard let data = restore?.edid ?? proposal?.data else { return }
        let confirmation = experimentalRisk == nil ? nil : typedConfirmation
        writeID += 1
        let id = writeID
        loadID += 1
        activity = .writing(progress: 0)
        step = .writing
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in self?.setProgress(value, write: id) }
        }
        var message = EDIDText.success(isRestore: restore != nil)
        var succeeded = true
        var offered: EDIDBackup?
        var keepPlugged = false
        let flash = isFlashCard
        heldReport = nil
        do {
            if let restore {
                try await service.restore(restore, to: device, typedConfirmation: confirmation, progress: progress)
            } else {
                try await service.write(data, to: device, typedConfirmation: confirmation, progress: progress)
            }
        } catch {
            succeeded = false
            message = EDIDText.message(for: error, during: restore == nil ? .write : .restore, flash: flash)
            offered = switch error as? EDIDWriteError {
            case .verifyFailed(let backup): backup
            case .transport, nil: restore ?? lastBackup
            default: nil
            }
            if flash, case .verifyFailed(let backup) = error as? EDIDWriteError {
                damagedCard = (device.id, backup)
                keepPlugged = true
            } else if let damagedCard, damagedCard.id == device.id {
                // A restore that did not start leaves the card as damaged as before.
                message = EDIDText.stillDamaged(error)
                offered = damagedCard.backup
                keepPlugged = true
            }
        }
        if succeeded, damagedCard?.id == device.id { damagedCard = nil }
        report = EDIDWriteReport(deviceID: device.id, deviceName: device.name, isRestore: restore != nil,
                                 succeeded: succeeded, message: message, restore: offered, keepPlugged: keepPlugged)
        activity = .idle
        step = .verified
        restoreCandidate = nil
        typedConfirmation = ""
        deviceChangedDuringWrite = false

        let pending = pendingDevice
        pendingDevice = nil
        if let pending, !Self.sameCard(device, pending) {
            setDevice(pending)
            return
        }
        if let pending { self.device = pending }
        if succeeded {
            current = .loaded(data: data, summary: codec.summarize(data))
            rebuildProposal()
        } else if keepPlugged {
            // Reading the whole flash again would only delay the restore.
            current = .failed("Not read again after the failed write.")
            rebuildProposal()
        } else {
            startLoading()
        }
        let gen = generation
        let list = await service.backups(for: device)
        if gen == generation { backups = Self.newestFirst(list) }
    }

    private func setProgress(_ value: Double, write id: Int) {
        guard id == writeID, case .writing(let old) = activity else { return }
        activity = .writing(progress: min(max(value, old), 1))
    }
}
