import CaptureContracts
import Foundation

/// Every sentence that depends on a value, kept apart from the views so it can be tested.
enum EDIDText {
    enum Operation { case read, backup, write, restore }

    static let keepPlugged = "Do not unplug the card."
    static let locked = "Turn on experimental writing to read this card's EDID."

    static let experimentalWarnings = [
        "Writing may permanently break this card.",
        "This has never been tested on real hardware.",
        "Do not unplug the card or let the Mac sleep during the write.",
        "Connect the card directly to the Mac, not through a hub.",
    ]

    static func success(isRestore: Bool) -> String {
        (isRestore ? "Backup restored and read back." : "EDID written and read back.")
            + " Unplug the card's USB cable and plug it in again, then do the same with the HDMI cable, so the console reads the new EDID."
    }

    static func describe(_ error: any Error) -> String {
        let text = error.localizedDescription
        return text.hasSuffix(".") ? text : text + "."
    }

    static func message(for error: any Error, during operation: Operation, flash: Bool = false) -> String {
        let writing = operation == .write || operation == .restore
        let safe = "Nothing was written."
        let unsure = "The app cannot tell whether anything was written. Keep the card plugged in and restore the backup. If the card is not listed, unplug it, plug it in again, then restore."
        guard let error = error as? EDIDWriteError else {
            return "\(describe(error)) " + (writing ? unsure : "\(safe) Unplug the card, plug it in again and retry.")
        }
        switch error {
        case .notSupported(let reason):
            return "This card does not support that: \(sentence(reason)) \(safe) Export the EDID file if you need it elsewhere."
        case .deviceNotFound:
            return "The card was not found. \(safe) Plug it in and try again."
        case .accessDenied:
            return "macOS refused access to the card. \(safe) Quit other apps that use the card, plug it in again and retry."
        case .unstableRead:
            return "Two reads of the card gave different bytes. \(safe) Plug the card into another USB port and try again."
        case .backupFailed(let reason):
            return "The backup could not be saved and checked: \(sentence(reason)) \(safe) Free up disk space and try again."
        case .invalidEDID(let issues):
            let first = issues.first.map { "\(sentence($0.message)) (byte \($0.offset))" } ?? "it failed validation."
            return "The EDID is not valid: \(first) \(safe) Choose another preset or file."
        case .unknownImage:
            return "The app does not recognise the memory layout of this card. \(safe) Do not write to this card; export the EDID file if you need it."
        case .deviceChanged:
            return "The card changed after the backup was made. \(safe) Start over to back up the card that is connected now."
        case .verifyFailed(let backup):
            let date = backup.date.formatted(date: .abbreviated, time: .shortened)
            guard flash else {
                return "A write was attempted and the card does not hold the expected bytes. Keep the card plugged in and restore the backup from \(date)."
            }
            return "\(keepPlugged) A write was attempted, and the card stopped answering or does not hold the expected bytes. While it has power, its running firmware may still accept a restore. Keep the Mac awake and restore the backup from \(date) now."
        case .confirmationRequired:
            return "The typed confirmation was missing. \(safe) Type WRITE exactly, then try again."
        case .transport(let reason):
            let head = "Communication with the card failed: \(sentence(reason))"
            // A flash write reports its own failures as `verifyFailed`, so this one came before it.
            if flash { return "\(head) \(safe)" }
            return writing ? "\(head) \(unsure)" : "\(head) \(safe) Plug the card in again and retry."
        }
    }

    /// A restore on a damaged card failed before writing. The usual advice to replug would lose the card.
    static func stillDamaged(_ error: any Error) -> String {
        let reason = switch error as? EDIDWriteError {
        case .transport(let text), .notSupported(let text), .backupFailed(let text): sentence(text)
        case .deviceNotFound: "The card did not answer."
        case .unstableRead: "Two reads of the card gave different bytes."
        default: describe(error)
        }
        return "\(keepPlugged) The restore did not start: \(reason) Keep the Mac awake and try Restore again."
    }

    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") ? text : text + "."
    }

    static func name(_ preset: EDIDPreset) -> String {
        switch preset {
        case .p1080at60: "1080p60"
        case .p1080at120: "1080p120"
        case .p1440at60: "1440p60"
        case .p2160at60: "4K60"
        }
    }

    static func name(_ audio: EDIDAudioCapability) -> String {
        switch audio {
        case .stereo: "Stereo PCM"
        case .pcm51: "5.1 PCM"
        case .pcm71: "7.1 PCM"
        case .dolbyDigital: "Dolby Digital"
        }
    }

    private static func mode(_ preset: EDIDPreset) -> (width: Int, height: Int, rate: Double) {
        switch preset {
        case .p1080at60: (1920, 1080, 60)
        case .p1080at120: (1920, 1080, 120)
        case .p1440at60: (2560, 1440, 60)
        case .p2160at60: (3840, 2160, 60)
        }
    }

    private static func largest(_ formats: [VideoFormat]) -> VideoFormat? {
        formats.max { ($0.width * $0.height, $0.frameRate) < ($1.width * $1.height, $1.frameRate) }
    }

    static func capabilityWarnings(_ choice: EDIDChoice, device: DeviceDescriptor) -> [String] {
        var out: [String] = []
        let wanted = mode(choice.preset)
        // 59.94 counts as 60.
        let fits = device.formats.contains { $0.width >= wanted.width && $0.height >= wanted.height && $0.frameRate >= wanted.rate - 0.5 }
        if !fits, let best = largest(device.formats) {
            out.append("The card does not deliver \(name(choice.preset)) to the Mac (largest listed mode: \(best.shortName)). The console may send it, but the picture arrives in one of the card's own modes, or not at all.")
        }
        let channels = device.audioInputChannels
        if channels == 0 {
            out.append("No audio input was found for this card, so no sound reaches the app whatever the EDID offers.")
            return out
        }
        switch choice.audio {
        case .stereo: break
        case .pcm51 where channels < 6:
            out.append("The card delivers \(channels) channels to the Mac. A console that sends 5.1 PCM will lose channels.")
        case .pcm71 where channels < 8:
            out.append("The card delivers \(channels) channels to the Mac. A console that sends 7.1 PCM will lose channels.")
        case .dolbyDigital where channels < 6:
            out.append("On a \(channels)-channel card, Dolby Digital works only if the card passes the signal to the Mac unchanged. If it resamples or mixes it, the app cannot decode it.")
        default: break
        }
        return out
    }

    static func importedWarnings(device: DeviceDescriptor) -> [String] {
        let best = largest(device.formats)?.shortName ?? "unknown"
        return ["The app does not compare an imported file with the card's limits. This card delivers at most \(best) and \(device.audioInputChannels) audio channels to the Mac."]
    }

    static func stepName(_ step: EDIDWriteStep, failed: Bool) -> String {
        switch step {
        case .backup: "Backup"
        case .review: "Review changes"
        case .confirm: "Confirm"
        case .writing: "Writing"
        case .verified: failed ? "Failed" : "Verified"
        }
    }

    static func hex(_ byte: UInt8?) -> String { byte.map { String(format: "%02X", $0) } ?? "none" }
    static func offset(_ value: Int) -> String { String(format: "0x%04X", value) }
}
