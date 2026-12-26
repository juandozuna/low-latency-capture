import CaptureContracts
import Foundation
import Testing
@testable import EDIDDevices

private func error(_ body: () async throws -> Void) async -> EDIDWriteError? {
    do {
        try await body()
        Issue.record("Expected an error")
    } catch let error as EDIDWriteError {
        return error
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
    return nil
}

private func isNotSupported(_ error: EDIDWriteError?) -> Bool {
    if case .notSupported = error { true } else { false }
}

private func restoreTarget(_ error: EDIDWriteError?) -> EDIDBackup? {
    if case .verifyFailed(let backup) = error { backup } else { nil }
}

struct SafeEDIDServiceTests {
    @Test func writeBacksUpProvesPathAndVerifies() async throws {
        let rig = Rig()
        let original = rig.card.image
        let log = ProgressLog()
        try await rig.write(progress: log.add)

        #expect(rig.card.writes == [original, rig.card.image])
        #expect(rig.card.image == makeImage(edid: makeEDID(serial: 2)))
        #expect(log.all == log.all.sorted())
        #expect(log.all.last == 1)
        #expect(log.all.allSatisfy { (0...1).contains($0) })
        let backup = try #require(await rig.service.backups(for: device()).first)
        #expect(try Data(contentsOf: backup.imageURL) == original)
        #expect(backup.sha256 == BackupStore.sha256(original))
        #expect(backup.edid == makeEDID())
        #expect(try await rig.service.currentEDID(of: device()) == makeEDID(serial: 2))
    }

    @Test func identicalWriteIsSkipped() async throws {
        let rig = Rig()
        try await rig.write(makeEDID())
        #expect(rig.card.writes.isEmpty)
    }

    @Test func unstableReadRefuses() async {
        let rig = Rig()
        rig.card.onRead = { n, image in n == 2 ? Data(image.reversed()) : image }
        #expect(await error { try await rig.write() } == .unstableRead)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func changedCardRefuses() async {
        let rig = Rig()
        rig.card.onRead = { n, image in n == 3 ? makeImage(edid: makeEDID(serial: 9)) : image }
        #expect(await error { try await rig.write() } == .deviceChanged)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func corruptedEDIDRefuses() async {
        let rig = Rig()
        var bad = makeEDID(serial: 2)
        bad[127] &+= 1
        let thrown = await error { try await rig.write(bad) }
        guard case .invalidEDID = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(rig.card.writes.isEmpty)
    }

    @Test func unknownImageRefusesButKeepsABackup() async {
        var image = makeImage()
        image[0] = 0
        let rig = Rig(FakeTransport(image))
        #expect(await error { try await rig.write() } == .unknownImage)
        #expect(rig.card.writes.isEmpty)
        #expect(await rig.service.backups(for: device()).count == 1)
    }

    @Test func failureDuringProofWriteStopsBeforeTheNewImage() async {
        let rig = Rig()
        let original = rig.card.image
        rig.card.onWrite = { _, _ in throw EDIDWriteError.deviceNotFound }
        #expect(restoreTarget(await error { try await rig.write() })?.sha256 == BackupStore.sha256(original))
        #expect(rig.card.writes == [original])
    }

    @Test func writeFailingMidwayCanBeRestored() async throws {
        let rig = Rig()
        let original = rig.card.image
        let damaged = Data(makeImage(edid: makeEDID(serial: 2)).prefix(0x200) + original.dropFirst(0x200))
        rig.card.onWrite = { n, new in
            guard n == 2 else { return new }
            rig.card.image = damaged
            throw EDIDWriteError.transport("unplugged")
        }
        let backup = try #require(restoreTarget(await error { try await rig.write() }))

        rig.card.onWrite = { $1 }
        try await rig.restore(backup)
        #expect(rig.card.image == original)
    }

    @Test func verifyMismatchReportsTheBackup() async {
        let rig = Rig()
        let original = rig.card.image
        rig.card.onWrite = { n, new in n == 2 ? original : new }
        #expect(restoreTarget(await error { try await rig.write() })?.sha256 == BackupStore.sha256(original))
    }

    @Test func secondReadBackMismatchFails() async {
        let rig = Rig()
        // Reads: two stable, one re-check, one after the proof write, two after the write.
        rig.card.onRead = { n, image in n == 6 ? Data(image.reversed()) : image }
        #expect(restoreTarget(await error { try await rig.write() }) != nil)
    }

    @Test func restoreRefusesATamperedBackup() async throws {
        let rig = Rig()
        let backup = try await rig.service.backUp(device())
        try makeImage(edid: makeEDID(serial: 7)).write(to: backup.imageURL)
        let thrown = await error { try await rig.restore(backup) }
        guard case .backupFailed = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(rig.card.writes.isEmpty)
    }

    @Test func restoreRefusesAnotherChipType() async throws {
        let rig = Rig()
        let backup = try await rig.service.backUp(device())
        let other = USBIdentity(vendorID: 0x345f, productID: 0x2130, locationID: usb.locationID)
        rig.service.allowsExperimentalWrites = true
        let target = device(.experimental(.ms2130Flash, risk: "test"), usb: other)
        let thrown = await error { try await rig.service.restore(backup, to: target, typedConfirmation: "WRITE") { _ in } }
        #expect(isNotSupported(thrown))
        #expect(rig.card.writes.isEmpty)
    }

    @Test func experimentalNeedsTheFlag() async {
        let rig = Rig()
        let target = device(.experimental(.ms2109EEPROM, risk: "test"))
        #expect(isNotSupported(await error { try await rig.write(to: target, confirmation: "WRITE") }))
        #expect(rig.card.writes.isEmpty)
        #expect(rig.card.reads == 0)
    }

    @Test(arguments: [nil, "", "write", "WRITE "])
    func experimentalNeedsTheExactConfirmation(_ typed: String?) async {
        let rig = Rig()
        rig.service.allowsExperimentalWrites = true
        let target = device(.experimental(.ms2109EEPROM, risk: "test"))
        #expect(await error { try await rig.write(to: target, confirmation: typed) } == .confirmationRequired)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func ms2130IsGatedEvenIfDescribedAsWritable() async {
        let rig = Rig()
        let flash = USBIdentity(vendorID: 0x345f, productID: 0x2130, locationID: 1)
        let target = device(.writable(.ms2130Flash), usb: flash)
        #expect(isNotSupported(await error { try await rig.write(to: target, confirmation: "WRITE") }))
        #expect(rig.card.writes.isEmpty)
    }

    @Test func hardwareFactoryRefusesMS2130() async {
        let service = SafeEDIDService(backupDirectory: Rig().directory)
        service.allowsExperimentalWrites = true
        let target = device(.experimental(.ms2130Flash, risk: "test"),
                            usb: USBIdentity(vendorID: 0x345f, productID: 0x2130, locationID: 1))
        let thrown = await error { try await service.write(makeEDID(), to: target, typedConfirmation: "WRITE") { _ in } }
        #expect(thrown == .notSupported(ImageTransports.ms2130Unsupported))
    }

    @Test func readOnlyAndUnknownCardsRefuse() async {
        let rig = Rig()
        #expect(await error { try await rig.write(to: device(.readOnly(reason: "No method"))) } == .notSupported("No method"))
        let wrong = USBIdentity(vendorID: 0xeba4, productID: 0x7588, locationID: 1)
        #expect(isNotSupported(await error { try await rig.write(to: device(usb: wrong)) }))
        #expect(rig.card.writes.isEmpty)
        #expect(rig.card.reads == 0)
    }

    @Test func anotherStickIsNeverUsed() async {
        let rig = Rig()
        rig.card.identity.usb.locationID += 1
        #expect(await error { try await rig.write() } == .deviceNotFound)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func removedDeviceRefuses() async {
        let rig = Rig()
        rig.card.onRead = { _, _ in throw EDIDWriteError.deviceNotFound }
        #expect(await error { try await rig.write() } == .deviceNotFound)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func unwritableBackupFolderRefuses() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "edid-tests-\(UUID().uuidString)")
        try Data().write(to: file)
        let rig = Rig(directory: file.appending(path: "Backups"))
        let thrown = await error { try await rig.write() }
        guard case .backupFailed = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(rig.card.writes.isEmpty)
    }

    @Test func damagedBackupDoesNotHideTheOthers() async throws {
        let rig = Rig()
        let first = try await rig.service.backUp(device())
        let second = try await rig.service.backUp(device())
        let broken = rig.directory.appending(path: "\(UUID().uuidString).json")
        try Data("{".utf8).write(to: broken)

        #expect(await rig.service.backups(for: device()).map(\.id) == [second.id, first.id])
        #expect(await rig.service.damagedBackupFiles().map(\.lastPathComponent) == [broken.lastPathComponent])
    }

    @Test func cancelledBeforeStartingWritesNothing() async {
        let rig = Rig()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await rig.write()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(rig.card.writes.isEmpty)
    }

    @Test func cancelDuringProofWriteFinishesItAndStops() async {
        let rig = Rig()
        let original = rig.card.image
        rig.card.onWrite = { _, new in
            withUnsafeCurrentTask { $0?.cancel() }
            return new
        }
        let task = Task { try await rig.write() }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(rig.card.writes == [original])
        #expect(rig.card.image == original)
    }

    @Test func cancelDuringTheWriteStillFinishesAndVerifies() async throws {
        let rig = Rig()
        rig.card.onWrite = { n, new in
            if n == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            return new
        }
        try await Task { try await rig.write() }.value
        #expect(rig.card.image == makeImage(edid: makeEDID(serial: 2)))
    }
}
