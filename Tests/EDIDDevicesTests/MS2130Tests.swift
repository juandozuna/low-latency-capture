import CaptureContracts
import Foundation
import Testing
@testable import EDIDDevices

private func transport(_ chip: FakeFlashChannel) throws -> MS2130Transport {
    try MS2130Transport(usb: flashUSB, channel: chip)
}

private func writeError(_ body: () async throws -> Void) async -> EDIDWriteError? {
    do {
        try await body()
        return nil
    } catch {
        return error as? EDIDWriteError
    }
}

private func restoreTarget(_ error: EDIDWriteError?) -> EDIDBackup? {
    if case .verifyFailed(let backup) = error { backup } else { nil }
}

struct MS2130TransportTests {
    @Test(arguments: [0x1_0000, 0x2_0000, 0x8_0000])
    func findsTheSizeFromTheWraparound(_ size: Int) throws {
        let chip = FakeFlashChannel(makeFirmware(size: size))
        let card = try transport(chip)
        #expect(try card.readImage { _ in } == chip.image)
        #expect(card.flashSize == size)
    }

    @Test func aSecondCopyOfTheHeaderIsNotAWrap() throws {
        var image = [UInt8](makeFirmware(size: 0x2_0000))
        image.replaceSubrange(0x1_0000..<0x1_0100, with: image[0..<0x100])
        let card = try transport(FakeFlashChannel(Data(image)))
        #expect(try card.readImage { _ in }.count == 0x2_0000)
    }

    @Test func noWrapMeansNoSizeAndNoWrite() throws {
        let chip = FakeFlashChannel()
        chip.wraps = false
        let card = try transport(chip)
        #expect(throws: EDIDWriteError.self) { _ = try card.readImage { _ in } }
        #expect(throws: EDIDWriteError.unknownImage) { try card.writeImage(makeFirmware()) { _ in } }
        #expect(chip.erases == 0)
    }

    @Test func blankFlashNeedsAnEarlierMeasurement() throws {
        let chip = FakeFlashChannel(Data(repeating: 0xff, count: 0x1_0000))
        let card = try transport(chip)
        #expect(throws: EDIDWriteError.self) { _ = try card.readImage { _ in } }
        card.assumeSize(0x1_0001)
        #expect(throws: EDIDWriteError.self) { _ = try card.readImage { _ in } }
        card.assumeSize(0x1_0000)
        #expect(try card.readImage { _ in } == chip.image)
    }

    @Test func writingNeedsASizeReadFromThisCard() throws {
        let chip = FakeFlashChannel()
        let card = try transport(chip)
        #expect(throws: EDIDWriteError.unknownImage) { try card.writeImage(chip.image) { _ in } }
        #expect(chip.erases == 0)
    }

    @Test func erasesOnceThenWritesTheWholeFlash() throws {
        let chip = FakeFlashChannel()
        let card = try transport(chip)
        _ = try card.readImage { _ in }
        let new = makeFirmware(edid: makeEDID(serial: 2))
        try card.writeImage(new) { _ in }
        #expect(chip.image == new)
        #expect(chip.erases == 1)
        #expect(chip.reports.filter { $0[0] == 0xf8 && $0[1] == 1 }.count == 256)
        // Pins 2 to 4 drive the flash, pin 5 reads it, the other bits are left alone.
        #expect(chip.sfr == [0xa0: 0x1d, 0xb0: 0x20])
    }

    @Test func refusesAnotherChip() {
        let chip = FakeFlashChannel()
        chip.chip = 0xa7
        #expect(throws: EDIDWriteError.self) { _ = try transport(chip) }
        #expect(chip.reports.count == 1)
        #expect(throws: EDIDWriteError.self) { _ = try MS2130Transport(usb: usb, channel: FakeFlashChannel()) }
    }
}

struct MS2130ServiceTests {
    @Test func nothingIsSentWhileExperimentalIsOff() async {
        let rig = FlashRig(enabled: false)
        #expect(await writeError { try await rig.write() } != nil)
        #expect(await writeError { _ = try await rig.service.currentEDID(of: flashDevice) } != nil)
        #expect(await writeError { _ = try await rig.service.backUp(flashDevice) } != nil)
        #expect(rig.chip.reports.isEmpty)
    }

    @Test func theWordIsRequiredToo() async {
        let rig = FlashRig()
        #expect(await writeError { try await rig.write(confirmation: nil) } == .confirmationRequired)
        #expect(rig.chip.reports.isEmpty)
    }

    @Test func backsUpTheWholeFlashAndChangesOnlyEDIDAndChecksums() async throws {
        let rig = FlashRig()
        let original = rig.chip.image
        try await rig.write()
        #expect(rig.chip.image == makeFirmware(edid: makeEDID(serial: 2)))
        #expect(rig.chip.erases == 1)
        let backup = try #require(await rig.service.backups(for: flashDevice).first)
        #expect(try Data(contentsOf: backup.imageURL) == original)
    }

    @Test func unknownSizeRefuses() async {
        let rig = FlashRig()
        rig.chip.wraps = false
        let thrown = await writeError { try await rig.write() }
        guard case .notSupported = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(rig.chip.erases == 0)
    }

    @Test func aBadWriteIsRetriedOnce() async throws {
        let rig = FlashRig()
        rig.chip.corrupt = { erase, flash in if erase == 1 { flash[0x500] ^= 1 } }
        try await rig.write()
        #expect(rig.chip.erases == 2)
        #expect(rig.chip.image == makeFirmware(edid: makeEDID(serial: 2)))
    }

    @Test func twoBadWritesAskForARestoreThatUsesTheSameHandle() async throws {
        let rig = FlashRig()
        let original = rig.chip.image
        rig.chip.corrupt = { _, flash in flash = [UInt8](repeating: 0xff, count: flash.count) }
        let backup = try #require(restoreTarget(await writeError { try await rig.write() }))
        #expect(rig.chip.erases == 2)

        rig.chip.corrupt = { _, _ in }
        try await rig.restore(backup)
        #expect(rig.chip.image == original)
    }

    @Test func aNewServiceCanRestoreABlankFlash() async throws {
        let first = FlashRig()
        let original = first.chip.image
        let backup = try await first.service.backUp(flashDevice)
        first.chip.flash = [UInt8](repeating: 0xff, count: original.count)

        let second = FlashRig(first.chip, directory: first.directory)
        try await second.restore(backup)
        #expect(first.chip.image == original)
    }

    @Test func failureMidwayCanBeRestored() async throws {
        let rig = FlashRig()
        let original = rig.chip.image
        rig.chip.onReport = { report in
            // Dies when the second page is about to be programmed, both times.
            if report[0] == 0xf8, report[1] == 1, report[3] == 1 { throw EDIDWriteError.transport("stall") }
        }
        let backup = try #require(restoreTarget(await writeError { try await rig.write() }))
        #expect(rig.chip.erases == 2)

        rig.chip.onReport = { _ in }
        try await rig.restore(backup)
        #expect(rig.chip.image == original)
    }

    @Test func aLostCardStillReportsTheBackup() async {
        let rig = FlashRig()
        var gone = false
        rig.chip.onReport = { report in
            if report[0] == 0xfe { gone = true }
            if gone { throw EDIDWriteError.deviceNotFound }
        }
        #expect(restoreTarget(await writeError { try await rig.write() }) != nil)
    }

    @Test func aCardThatStopsAnsweringBeforeTheWriteSaysSo() async {
        let rig = FlashRig()
        rig.chip.onReport = { report in if report[0] == 0xf7 { throw EDIDWriteError.deviceNotFound } }
        let thrown = await writeError { try await rig.write() }
        guard case .transport(let reason) = thrown else { Issue.record("\(String(describing: thrown))"); return }
        #expect(reason.contains("stopped answering"))
        #expect(rig.chip.erases == 0)
    }
}
