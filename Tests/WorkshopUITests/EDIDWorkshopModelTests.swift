import CaptureContracts
import Foundation
import Testing
@testable import WorkshopUI

@MainActor struct EDIDWorkshopModelTests {
    // MARK: Flow

    @Test func goesThroughEveryStep() async {
        let service = FakeService()
        service.progressValues = [0.5]
        let model = await loaded(service)
        #expect(model.current == .loaded(data: service.card, summary: FakeCodec().summarize(service.card)))
        #expect(model.step == .backup)
        model.choose(EDIDChoice(audio: .pcm51))
        #expect(model.proposal?.changes?.map(\.offset) == [1])
        #expect(!model.canContinue)

        await model.backUp()
        #expect(model.step == .review)
        #expect(model.backups.count == 1)
        model.continueToConfirm()
        #expect(model.step == .confirm)
        #expect(model.canWrite)

        await model.write()
        #expect(model.step == .verified)
        #expect(model.activity == .idle)
        #expect(model.report?.succeeded == true)
        #expect(model.report?.message.contains("USB") == true)
        #expect(model.report?.message.contains("HDMI") == true)
        #expect(service.writes.map(\.data) == [Data([1, 2, 0, 0])])
        #expect(service.writes.first?.confirmation == nil)
        #expect(model.proposal?.changes?.isEmpty == true)

        model.startOver()
        await model.loadTask?.value
        #expect(model.step == .backup)
        #expect(model.report == nil)
    }

    @Test func identicalEDIDCannotContinue() async {
        let model = await loaded(FakeService())
        await model.backUp()
        #expect(model.proposal?.changes?.isEmpty == true)
        #expect(!model.canContinue)
    }

    @Test func cancelReturnsToReview() async {
        let model = await atConfirm(FakeService())
        model.cancelConfirm()
        #expect(model.step == .review)
    }

    @Test func choiceIsLockedAtConfirm() async {
        let model = await atConfirm(FakeService())
        model.choose(EDIDChoice(preset: .p2160at60))
        model.importEDID(Data([9, 9]), name: "x.bin")
        #expect(model.choice == EDIDChoice(audio: .pcm51))
        #expect(model.proposal?.fileName == nil)
    }

    @Test func importReplacesPresetAndInvalidFileBlocksContinue() async {
        let model = await loaded(FakeService())
        await model.backUp()
        model.importEDID(Data([7, 7, 7, 7]), name: "good.bin")
        #expect(model.proposal?.fileName == "good.bin")
        #expect(model.canContinue)
        model.importEDID(Data([0xBD, 0]), name: "bad.bin")
        #expect(!model.canContinue)
        model.usePreset()
        #expect(model.proposal?.fileName == nil)
    }

    @Test func importRejectsBadSizes() async {
        let model = await loaded(FakeService())
        for data in [Data(), Data(count: 32_769)] {
            model.importEDID(data, name: "x.bin")
            #expect(model.fileMessage != nil)
            #expect(model.proposal?.fileName == nil)
        }
    }

    @Test func importReportsUnreadableFile() async {
        let model = await loaded(FakeService())
        model.importEDID(from: URL(fileURLWithPath: "/nonexistent/x.bin"))
        #expect(model.fileMessage?.contains("x.bin") == true)
    }

    @Test func buildFailureIsShown() async {
        let model = await loaded(FakeService(), codec: FakeCodec(buildFails: true))
        #expect(model.proposal == nil)
        #expect(model.proposalError?.contains("No timing") == true)
    }

    // MARK: Device support

    @Test func readOnlyCanBuildButNotWrite() async {
        let service = FakeService()
        let model = await loaded(service, device(support: .readOnly(reason: "No method.")))
        model.choose(EDIDChoice(audio: .pcm71))
        #expect(model.proposal?.data == Data([1, 3, 0, 0]))
        #expect(!model.hasWriteMethod)
        #expect(!model.canBackUp)
        await model.backUp()
        model.requestRestore(FakeService.backup())
        #expect(model.step == .backup)
        #expect(service.backUpCalls == 0)
    }

    @Test func encoderManagedNeverReads() async {
        let model = await loaded(FakeService(), device(support: .managedByEncoder(nil), kind: .ndi))
        #expect(model.current == .none)
        #expect(model.loadTask == nil)
        #expect(!model.canBackUp)
    }

    @Test func experimentalNeedsEnablingAndTheWord() async {
        let service = FakeService()
        let off = await loaded(service, device(support: experimental))
        #expect(!off.canBackUp)

        let model = await atConfirm(service, device(support: experimental))
        for wrong in ["", "write", "WRITE ", "WRIT"] {
            model.typedConfirmation = wrong
            #expect(!model.canWrite)
            await model.write()
        }
        #expect(service.writes.isEmpty)
        model.typedConfirmation = "WRITE"
        #expect(model.canWrite)
        await model.write()
        #expect(service.writes.first?.confirmation == "WRITE")
        #expect(model.typedConfirmation == "")
    }

    @Test func experimentalRestoreNeedsTheWord() async {
        let service = FakeService()
        let model = await loaded(service, device(support: experimental))
        model.experimentalEnabled = true
        model.requestRestore(FakeService.backup())
        #expect(!model.canWrite)
        model.typedConfirmation = "WRITE"
        await model.write()
        #expect(service.restores.first?.confirmation == "WRITE")
        #expect(model.report?.isRestore == true)
        #expect(model.report?.succeeded == true)
    }

    // MARK: Flash cards

    @Test func theSwitchDrivesTheServiceAndResetsWithTheDevice() async {
        let service = FakeService()
        service.allowsExperimentalWrites = true
        let model = await loaded(service, device(support: experimental))
        #expect(!service.allowsExperimentalWrites)
        #expect(service.reads == 0)
        model.experimentalEnabled = true
        #expect(service.allowsExperimentalWrites)
        await model.loadTask?.value
        #expect(service.reads == 1)
        model.setDevice(device("b", support: experimental))
        #expect(!model.experimentalEnabled)
        #expect(!service.allowsExperimentalWrites)
    }

    @Test func failedFlashWriteKeepsTheCardPluggedAndOffersRestore() async {
        let service = FakeService()
        let backup = FakeService.backup()
        service.writeError = EDIDWriteError.verifyFailed(restore: backup)
        let model = await atConfirm(service, device(support: experimental))
        await model.loadTask?.value
        let reads = service.reads
        model.typedConfirmation = "WRITE"
        await model.write()
        #expect(model.report?.keepPlugged == true)
        #expect(model.report?.message.hasPrefix("Do not unplug the card.") == true)
        #expect(model.report?.restore == backup)
        #expect(model.canRestoreFromReport)
        #expect(service.reads == reads)

        // Backing out of the confirmation keeps the warning.
        model.requestRestore(backup)
        model.cancelConfirm()
        #expect(model.report?.keepPlugged == true)

        service.writeError = EDIDWriteError.transport("Timeout")
        model.requestRestore(backup)
        model.typedConfirmation = "WRITE"
        await model.write()
        #expect(model.report?.keepPlugged == true)
        #expect(model.report?.message.hasPrefix("Do not unplug the card.") == true)
        #expect(model.report?.message.contains("plug it in again") == false)
        #expect(model.report?.restore == backup)

        service.writeError = nil
        model.requestRestore(backup)
        model.typedConfirmation = "WRITE"
        await model.write()
        #expect(model.report?.succeeded == true)
        #expect(model.report?.keepPlugged == false)
    }

    @Test func experimentalWarningsCoverTheRisks() {
        let text = EDIDText.experimentalWarnings.joined(separator: " ")
        for phrase in ["permanently break", "never been tested", "unplug", "sleep", "not through a hub"] {
            #expect(text.contains(phrase))
        }
    }

    // MARK: Errors

    nonisolated static let errors: [EDIDWriteError] = [
        .notSupported("Nope"), .deviceNotFound, .accessDenied, .unstableRead, .backupFailed("Disk full"),
        .invalidEDID([EDIDIssue(message: "Bad checksum", offset: 127, isFatal: true)]), .unknownImage,
        .deviceChanged, .verifyFailed(restore: FakeService.backup()), .confirmationRequired, .transport("Timeout"),
    ]

    @Test(arguments: errors) func writeErrorSaysWhatHappened(_ error: EDIDWriteError) async {
        let service = FakeService()
        service.writeError = error
        let model = await atConfirm(service)
        await model.write()
        await model.loadTask?.value
        let report = model.report
        #expect(report?.succeeded == false)
        #expect(model.activity == .idle)
        #expect(model.displayedStep == .verified)
        switch error {
        case .verifyFailed(let backup):
            #expect(report?.message.contains("write was attempted") == true)
            #expect(report?.restore == backup)
        case .transport:
            #expect(report?.message.contains("cannot tell") == true)
            #expect(report?.restore != nil)
        default:
            #expect(report?.message.contains("Nothing was written") == true)
            #expect(report?.restore == nil)
        }
    }

    @Test func messagesAreDistinct() {
        let messages = Self.errors.map { EDIDText.message(for: $0, during: .write) }
        #expect(Set(messages).count == Self.errors.count)
    }

    @Test(arguments: errors) func backupErrorStaysOnBackup(_ error: EDIDWriteError) async {
        let service = FakeService()
        service.backupError = error
        let model = await loaded(service)
        await model.backUp()
        #expect(model.step == .backup)
        #expect(model.activity == .idle)
        #expect(model.problem != nil)
        #expect(model.canBackUp)
    }

    @Test func unknownWriteErrorIsNotCalledSafe() async {
        let service = FakeService()
        service.writeError = BuildFailure()
        let model = await atConfirm(service)
        await model.write()
        #expect(model.report?.message.contains("cannot tell") == true)
    }

    @Test func readErrorCanBeRetried() async {
        let service = FakeService()
        service.readError = EDIDWriteError.accessDenied
        let model = await loaded(service)
        guard case .failed(let message) = model.current else { Issue.record("not failed"); return }
        #expect(message.contains("Nothing was written"))
        #expect(model.proposal?.changes == nil)
        service.readError = nil
        model.reload()
        await model.loadTask?.value
        #expect(model.proposal?.changes != nil)
    }

    @Test func failedWriteOffersRestore() async {
        let service = FakeService()
        let backup = FakeService.backup()
        service.writeError = EDIDWriteError.verifyFailed(restore: backup)
        let model = await atConfirm(service)
        await model.write()
        service.writeError = nil
        model.requestRestore(backup)
        #expect(model.report == nil)
        #expect(model.step == .confirm)
        await model.write()
        #expect(service.restores.map(\.backup) == [backup])
        #expect(model.report?.succeeded == true)
    }

    // MARK: Races

    @Test func staleLoadIsDropped() async {
        let service = FakeService()
        let gate = Gate()
        service.readGate = gate
        let model = EDIDWorkshopModel(service: service, codec: FakeCodec())
        model.setDevice(device("a"))
        let first = model.loadTask
        await gate.untilArrived()
        service.readGate = nil
        service.card = Data([2, 2, 0, 0])
        model.setDevice(device("b"))
        await model.loadTask?.value
        await gate.open()
        await first?.value
        #expect(model.current == .loaded(data: Data([2, 2, 0, 0]), summary: FakeCodec().summarize(Data([2]))))
    }

    @Test func swapDuringBackupDropsTheResult() async {
        let service = FakeService()
        let gate = Gate()
        service.backupGate = gate
        let model = await loaded(service)
        let backup = Task { await model.backUp() }
        await gate.untilArrived()
        model.setDevice(device("b"))
        await gate.open()
        await backup.value
        await model.loadTask?.value
        #expect(model.step == .backup)
        #expect(model.activity == .idle)
        #expect(model.device?.id.rawValue == "b")
    }

    @Test func doubleClicksRunOnce() async {
        let service = FakeService()
        let backupGate = Gate(), writeGate = Gate()
        service.backupGate = backupGate
        service.writeGate = writeGate
        let model = await loaded(service)
        model.choose(EDIDChoice(audio: .pcm51))

        let backup = Task { await model.backUp() }
        await backupGate.untilArrived()
        await model.backUp()
        await backupGate.open()
        await backup.value
        #expect(service.backUpCalls == 1)

        model.continueToConfirm()
        let write = Task { await model.write() }
        await writeGate.untilArrived()
        await model.write()
        await writeGate.open()
        await write.value
        #expect(service.writes.count == 1)
    }

    @Test func unplugDuringWriteWaitsForTheResult() async {
        let service = FakeService()
        let gate = Gate()
        service.writeGate = gate
        service.writeError = EDIDWriteError.transport("Unplugged")
        let model = await atConfirm(service)
        let write = Task { await model.write() }
        await gate.untilArrived()

        #expect(model.isWriting)
        #expect(!model.canClose)
        model.setDevice(nil)
        model.startOver()
        model.cancelConfirm()
        #expect(model.isWriting)
        #expect(model.deviceChangedDuringWrite)
        #expect(model.device != nil)

        await gate.open()
        await write.value
        #expect(model.device == nil)
        #expect(model.canClose)
        #expect(model.report?.succeeded == false)
        #expect(model.report?.deviceName == "Card a")
    }

    @Test func replugDuringWriteKeepsTheCard() async {
        let service = FakeService()
        let gate = Gate()
        service.writeGate = gate
        let model = await atConfirm(service)
        let write = Task { await model.write() }
        await gate.untilArrived()
        model.setDevice(nil)
        model.setDevice(device())
        #expect(!model.deviceChangedDuringWrite)
        await gate.open()
        await write.value
        #expect(model.device?.id.rawValue == "a")
        #expect(model.report?.succeeded == true)
    }

    @Test func successMessageSurvivesTheReplugItAsksFor() async {
        let model = await atConfirm(FakeService())
        await model.write()
        model.setDevice(nil)
        model.setDevice(device())
        await model.loadTask?.value
        #expect(model.report?.succeeded == true)
    }

    @Test func failureStaysWithItsCardAndSuccessDoesNot() async {
        let service = FakeService()
        service.writeError = EDIDWriteError.transport("Timeout")
        let failed = await atConfirm(service)
        await failed.write()
        failed.setDevice(device("b"))
        #expect(failed.report?.deviceName == "Card a")
        #expect(!failed.canRestoreFromReport)
        failed.setDevice(device("a"))
        #expect(failed.canRestoreFromReport)

        let succeeded = await atConfirm(FakeService())
        await succeeded.write()
        succeeded.setDevice(device("b"))
        #expect(succeeded.report == nil)
    }

    // MARK: Capability warnings

    @Test func warnsAboutLostChannels() {
        let stereo = device(channels: 2)
        #expect(EDIDText.capabilityWarnings(EDIDChoice(), device: stereo).isEmpty)
        #expect(EDIDText.capabilityWarnings(EDIDChoice(audio: .pcm51), device: stereo).first?.contains("lose channels") == true)
        #expect(EDIDText.capabilityWarnings(EDIDChoice(audio: .pcm71), device: device(channels: 6)).first?.contains("7.1") == true)
        #expect(EDIDText.capabilityWarnings(EDIDChoice(audio: .pcm51), device: device(channels: 6)).isEmpty)
        #expect(EDIDText.capabilityWarnings(EDIDChoice(audio: .dolbyDigital), device: stereo).first?.contains("unchanged") == true)
        #expect(EDIDText.capabilityWarnings(EDIDChoice(), device: device(channels: 0)).first?.contains("No audio input") == true)
    }

    @Test func warnsAboutModesTheCardDoesNotDeliver() {
        for preset in [EDIDPreset.p1080at120, .p1440at60, .p2160at60] {
            #expect(EDIDText.capabilityWarnings(EDIDChoice(preset: preset), device: device()).count == 1)
        }
    }
}
