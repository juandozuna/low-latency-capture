import CaptureContracts
import Foundation
@testable import WorkshopUI

/// Holds callers until opened, to put a device change between a call and its result.
actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0

    func wait() async {
        arrivals += 1
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func untilArrived() async {
        while arrivals == 0 { await Task.yield() }
    }
}

final class FakeService: EDIDService, @unchecked Sendable {
    var allowsExperimentalWrites = false
    private(set) var reads = 0
    var card = Data([1, 1, 0, 0])
    var saved: [EDIDBackup] = []
    var readError: (any Error)?
    var backupError: (any Error)?
    var writeError: (any Error)?
    var progressValues: [Double] = []
    var readGate: Gate?
    var backupGate: Gate?
    var writeGate: Gate?
    private(set) var backUpCalls = 0
    private(set) var writes: [(data: Data, confirmation: String?)] = []
    private(set) var restores: [(backup: EDIDBackup, confirmation: String?)] = []

    static func backup(_ edid: Data = Data([1, 1, 0, 0]), age: TimeInterval = 0) -> EDIDBackup {
        EDIDBackup(date: Date(timeIntervalSince1970: 1_000_000 - age), deviceLabel: "Fake",
                   imageURL: URL(fileURLWithPath: "/dev/null"), sha256: "", edid: edid)
    }

    func currentEDID(of device: DeviceDescriptor) async throws -> Data {
        reads += 1
        let data = card
        await readGate?.wait()
        if let readError { throw readError }
        return data
    }

    func backups(for device: DeviceDescriptor) async -> [EDIDBackup] { saved }

    func damagedBackupFiles() async -> [URL] { [] }
    func backUp(_ device: DeviceDescriptor) async throws -> EDIDBackup {
        backUpCalls += 1
        await backupGate?.wait()
        if let backupError { throw backupError }
        let backup = Self.backup(card)
        saved.append(backup)
        return backup
    }

    func write(_ edid: Data, to device: DeviceDescriptor, typedConfirmation: String?, progress: @escaping @Sendable (Double) -> Void) async throws {
        writes.append((edid, typedConfirmation))
        progressValues.forEach(progress)
        await writeGate?.wait()
        if let writeError { throw writeError }
        card = edid
    }

    func restore(_ backup: EDIDBackup, to device: DeviceDescriptor, typedConfirmation: String?, progress: @escaping @Sendable (Double) -> Void) async throws {
        restores.append((backup, typedConfirmation))
        await writeGate?.wait()
        if let writeError { throw writeError }
        card = backup.edid
    }
}

struct BuildFailure: LocalizedError {
    var errorDescription: String? { "No timing for this mode" }
}

/// Byte 0 is the preset, byte 1 the audio choice. A first byte of 0xBD is invalid.
struct FakeCodec: EDIDCodec {
    var buildFails = false

    func summarize(_ data: Data) -> EDIDSummary {
        let issues = data.first == 0xBD ? [EDIDIssue(message: "Bad header", offset: 0, isFatal: true)] : []
        return EDIDSummary(name: "Fake", manufacturer: "FAK", modes: [], audio: [], supportsHDR10: false, issues: issues)
    }

    func build(_ choice: EDIDChoice, name: String) throws -> Data {
        if buildFails { throw BuildFailure() }
        let preset = EDIDPreset.allCases.firstIndex(of: choice.preset)! + 1
        let audio = EDIDAudioCapability.allCases.firstIndex(of: choice.audio)! + 1
        return Data([UInt8(preset), UInt8(audio), 0, 0])
    }

    func diff(_ before: Data, _ after: Data) -> [ByteChange] {
        (0..<max(before.count, after.count)).compactMap { index in
            let old = index < before.count ? before[before.startIndex + index] : nil
            let new = index < after.count ? after[after.startIndex + index] : nil
            return old == new ? nil : ByteChange(offset: index, before: old, after: new)
        }
    }
}

func device(_ id: String = "a", support: EDIDSupport = .writable(.ms2109EEPROM), channels: Int = 2,
            kind: DeviceKind = .usb) -> DeviceDescriptor {
    DeviceDescriptor(id: DeviceID(rawValue: id), kind: kind, name: "Card \(id)",
                     formats: [VideoFormat(width: 1920, height: 1080, frameRate: 60, pixelFormat: 0, codec: .mjpeg)],
                     audioInputChannels: channels, edidSupport: support)
}

let experimental = EDIDSupport.experimental(.ms2130Flash, risk: "Firmware.")

@MainActor func loaded(_ service: FakeService, _ device: DeviceDescriptor = device(), codec: FakeCodec = .init()) async -> EDIDWorkshopModel {
    let model = EDIDWorkshopModel(service: service, codec: codec)
    model.setDevice(device)
    await model.loadTask?.value
    return model
}

/// A loaded model taken to the confirm step with 5.1 audio, which differs from the card.
@MainActor func atConfirm(_ service: FakeService, _ card: DeviceDescriptor = device()) async -> EDIDWorkshopModel {
    let model = await loaded(service, card)
    model.experimentalEnabled = true
    model.choose(EDIDChoice(audio: .pcm51))
    await model.backUp()
    model.continueToConfirm()
    return model
}
