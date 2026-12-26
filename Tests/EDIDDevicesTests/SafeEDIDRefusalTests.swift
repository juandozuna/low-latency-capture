import CaptureContracts
import Foundation
import Testing
@testable import EDIDDevices

private func thrown(_ body: () async throws -> Void) async -> EDIDWriteError? {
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

/// The MS2109 ROM as the HID interface shows it, over a 2 KB EEPROM.
private final class SimulatedChip: HIDFeatureChannel, @unchecked Sendable {
    var eeprom = [UInt8](makeImage())
    private(set) var written = 0
    private var reply = [UInt8]()

    func send(_ report: [UInt8]) throws {
        let address = Int(report[1]) << 8 | Int(report[2])
        reply = report
        switch report[0] {
        case 0xb5: reply[3] = address == 0xf800 ? 0xa7 : 0
        case 0xe5: for i in 0..<5 { reply[3 + i] = eeprom[(address + i) % eeprom.count] }
        case 0xe6:
            eeprom[address] = report[3]
            written += 1
        default: Issue.record("Unexpected command \(report[0])")
        }
    }

    func receive() throws -> [UInt8] { reply }
}

/// EDIDs of the given length that are otherwise well formed.
private func edid(blocks: Int) -> Data {
    var bytes = [UInt8](makeEDID(serial: 2))
    bytes[126] = UInt8(blocks - 1)
    bytes[127] = 0 &- bytes[0..<127].reduce(0, &+)
    let extensionBlock = Array(bytes[128..<256])
    bytes = Array(bytes.prefix(128))
    for _ in 1..<blocks { bytes += extensionBlock }
    return Data(bytes)
}

struct SafeEDIDRefusalTests {
    @Test func proofWriteReadBackMismatchStopsThere() async {
        let rig = Rig()
        let original = rig.card.image
        // Reads: two stable, one re-check, then the read-back of the proof write.
        rig.card.onRead = { n, image in n == 4 ? Data(image.reversed()) : image }
        let error = await thrown { try await rig.write() }
        guard case .verifyFailed(let backup) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(backup.sha256 == BackupStore.sha256(original))
        #expect(rig.card.writes == [original])
    }

    @Test(arguments: [edid(blocks: 1), edid(blocks: 3), Data(makeEDID(serial: 2).prefix(255))])
    func wrongSizeEDIDWritesNothing(_ wrong: Data) async {
        let rig = Rig()
        let error = await thrown { try await rig.write(wrong) }
        guard case .invalidEDID = error else { Issue.record("\(String(describing: error))"); return }
        #expect(rig.card.writes.isEmpty)
    }

    @Test func restoreRefusesUnstableReads() async throws {
        let rig = Rig()
        let backup = try await rig.service.backUp(device())
        let seen = rig.card.reads
        rig.card.image = makeImage(edid: makeEDID(serial: 3))
        rig.card.onRead = { n, image in n == seen + 2 ? Data(image.reversed()) : image }
        #expect(await thrown { try await rig.restore(backup) } == .unstableRead)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func restoreRefusesACardThatChanged() async throws {
        let rig = Rig()
        let backup = try await rig.service.backUp(device())
        let seen = rig.card.reads
        rig.card.image = makeImage(edid: makeEDID(serial: 3))
        rig.card.onRead = { n, image in n == seen + 3 ? makeImage(edid: makeEDID(serial: 4)) : image }
        #expect(await thrown { try await rig.restore(backup) } == .deviceChanged)
        #expect(rig.card.writes.isEmpty)
    }

    @Test func encoderManagedDevicesAreNeverTouched() async throws {
        let rig = Rig()
        let backup = try await rig.service.backUp(device())
        let reads = rig.card.reads
        let target = device(.managedByEncoder(nil))
        let expected = EDIDWriteError.notSupported("The encoder manages its own EDID")
        #expect(await thrown { try await rig.write(to: target) } == expected)
        #expect(await thrown { try await rig.restore(backup, to: target) } == expected)
        #expect(await thrown { _ = try await rig.service.backUp(target) } == expected)
        #expect(await thrown { _ = try await rig.service.currentEDID(of: target) } == expected)
        #expect(rig.card.writes.isEmpty)
        #expect(rig.card.reads == reads)
    }

    @Test func writesThroughTheRealTransportChangingOnlyEDIDAndChecksums() async throws {
        let chip = SimulatedChip()
        let original = chip.eeprom
        let folder = FileManager.default.temporaryDirectory.appending(path: "edid-tests-\(UUID().uuidString)")
        let service = SafeEDIDService(backupDirectory: folder) { target, _ in
            try MS2109Transport(usb: target.usb!, channel: chip)
        }
        // Most serials keep the byte sum, as the EDID checksum cancels them. Take one that does not,
        // so the trailer checksum has to move too.
        let checksums = 0x330..<0x334 // after 0x30 bytes of header and 0x300 of code
        let new = try #require((2...255).lazy.map { makeEDID(serial: UInt8($0)) }
            .first { Array(makeImage(edid: $0)[checksums]) != Array(original[checksums]) })
        try await service.write(new, to: device(), typedConfirmation: nil) { _ in }

        #expect(chip.written == 2 * 2048) // the proof write, then the new image
        #expect(Data(chip.eeprom) == makeImage(edid: new))
        let edidBytes = 0x182..<0x182 + 256
        let changed = original.indices.filter { original[$0] != chip.eeprom[$0] }
        #expect(changed.allSatisfy { edidBytes.contains($0) || checksums.contains($0) })
        #expect(changed.contains { edidBytes.contains($0) })
        #expect(changed.contains { checksums.contains($0) })
        #expect(try await service.currentEDID(of: device()) == new)
    }
}
