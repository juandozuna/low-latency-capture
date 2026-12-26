import CaptureContracts
import Foundation

enum Severity: Equatable {
    case neutral, ok, warning, bad
}

struct Status: Equatable {
    var severity: Severity
    var text: String
}

enum DeviceText {
    static func linkSpeed(_ device: DeviceDescriptor) -> String {
        guard let bits = device.linkSpeed else { return device.kind == .ndi ? "Network" : "Link speed unknown" }
        let speed = bits >= 1_000_000_000
            ? "\(number(Double(bits) / 1e9)) Gb/s"
            : "\(number(Double(bits) / 1e6)) Mb/s"
        switch bits {
        case 480_000_000: return speed + " (USB 2.0)"
        case 5_000_000_000...: return speed + " (USB 3)"
        default: return speed
        }
    }

    static func wireFormat(_ device: DeviceDescriptor) -> String {
        var names: [String] = []
        for format in device.wireFormats {
            let name = codec(format.codec)
            if !names.contains(name) { names.append(name) }
        }
        if names.isEmpty { return device.kind == .ndi ? "NDI" : "Not reported" }
        return names.joined(separator: ", ")
    }

    static func codec(_ codec: WireCodec) -> String {
        switch codec {
        case .mjpeg: return "MJPEG"
        case .uncompressed: return "Uncompressed"
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        case .ndi: return "NDI"
        case .unknown: return "Unknown"
        }
    }

    /// Stable order, so rows do not shuffle between updates.
    static func warnings(_ device: DeviceDescriptor) -> [String] {
        let all: [(DeviceWarning, String)] = [
            (.slowLink, "Running at USB 2 speed. Use a USB 3 port or cable."),
            (.compressedOnly, "Sends MJPEG only"),
            (.experimentalEDID, "EDID write is experimental"),
            (.unreadableDetails, "USB details could not be read"),
            (.noAudioDevice, "No HDMI audio input found"),
        ]
        return all.filter { device.warnings.contains($0.0) }.map(\.1)
    }

    static func status(of id: DeviceID, selected: DeviceID?, phase: StagePhase) -> Status {
        guard id == selected else { return Status(severity: .neutral, text: "Available") }
        switch phase {
        case .noDevice: return Status(severity: .neutral, text: "Available")
        case .cameraPermission(.denied): return Status(severity: .bad, text: "Camera access off")
        case .cameraPermission: return Status(severity: .warning, text: "Needs camera access")
        case .connecting: return Status(severity: .neutral, text: "Connecting")
        case .playing: return Status(severity: .ok, text: "Playing")
        case .noPicture: return Status(severity: .warning, text: "No picture")
        case .unplugged: return Status(severity: .bad, text: "Unplugged, waiting")
        case .inUseElsewhere: return Status(severity: .warning, text: "In use by another app")
        case .failed: return Status(severity: .bad, text: "Failed")
        }
    }

    static func title(device: DeviceDescriptor?, phase: StagePhase) -> String {
        if let device { return device.name }
        if case .unplugged(let name) = phase { return name }
        return "No device"
    }

    static func summary(device: DeviceDescriptor?, phase: StagePhase, video: VideoSettings, audio: DetectedAudioFormat) -> String {
        switch phase {
        case .noDevice: return "Plug in a capture card"
        case .cameraPermission(.denied): return "Camera access off"
        case .cameraPermission: return "Waiting for camera access"
        case .connecting: return "Connecting"
        case .noPicture: return "No picture"
        case .unplugged: return "Card unplugged"
        case .inUseElsewhere(let current): return "In use at \(format(current))"
        case .failed: return "Capture failed"
        case .playing: break
        }
        var parts: [String] = []
        if let chosen = video.format { parts.append("\(chosen.shortName) \(codec(chosen.codec))") }
        if audio != .none { parts.append(audioFormat(audio)) }
        parts.append(displayMode(video.displayMode))
        return parts.joined(separator: " · ")
    }

    static func format(_ format: VideoFormat) -> String {
        "\(format.width)x\(format.height) at \(number(format.frameRate)) fps"
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }

    static func displayMode(_ mode: DisplayMode) -> String {
        mode == .lowestLatency ? "Lowest latency" : "Smooth"
    }

    static func judderWarning(video: VideoSettings, current: DisplayInfo?, displays: [DisplayInfo]) -> String? {
        guard let fps = video.format?.frameRate, fps > 0, let current else { return nil }
        let clean = displays.first { display in
            let ratio = display.refreshRate / fps
            return ratio >= 0.98 && abs(ratio - ratio.rounded()) <= 0.02
        }
        let alternative = clean.map { ", or move to \($0.name)" } ?? ""
        return "\(number(fps)) fps on a \(number(current.refreshRate)) Hz display judders with V-Sync. Use Lowest latency\(alternative)."
    }

    static func audioFormat(_ format: DetectedAudioFormat) -> String {
        switch format {
        case .none: return "No audio"
        case .pcm(let channels): return "PCM \(layout(channels))"
        case .dolbyDigital(let channels): return "Dolby Digital \(layout(channels))"
        case .dolbyDigitalPlus(let channels): return "Dolby Digital Plus \(layout(channels))"
        case .unsupported(let name): return "Unsupported: \(name)"
        }
    }

    static func layout(_ channels: Int) -> String {
        switch channels {
        case 1: return "mono"
        case 2: return "stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels) channels"
        }
    }

    static func unsupportedExplanation(_ format: DetectedAudioFormat) -> String? {
        guard case .unsupported(let name) = format else { return nil }
        return "\(name) cannot be decoded, so sound is muted. Set the console audio output to PCM or Dolby Digital."
    }

    static func stereoOnlyNote(_ device: DeviceDescriptor?) -> String? {
        guard let device, device.kind == .usb, (1...2).contains(device.audioInputChannels) else { return nil }
        return "This card delivers stereo only, so PCM surround does not reach the Mac."
    }
}

extension DeviceText {
    static func inputGainWarning(_ status: AudioStatus, isUSB: Bool) -> String? {
        guard isUSB, status.isRunning else { return nil }
        return switch status.inputGain {
        case .adjusted: "The card's input volume is not at 0 dB. PCM sound is fine, but Dolby would play as loud noise. Set the card's input to 0 dB in Audio MIDI Setup."
        case .muted: "The card's input is muted in macOS. Unmute it in Audio MIDI Setup."
        case .unknown: "The card's input volume could not be read. If Dolby plays as noise, set the card's input to 0 dB in Audio MIDI Setup."
        case .unity: nil
        }
    }
}

extension DeviceText {
    /// Sound over the same HDMI cable proves the signal is there, so the card's video side is stuck.
    static func noPictureAdvice(device: DeviceDescriptor?, audio: AudioStatus) -> String {
        if device?.kind == .usb, audio.isRunning, audio.peaks.contains(where: { $0 > 0.001 }) {
            return "Sound still arrives, so the HDMI signal is fine and the card has stopped sending usable video. If it does not come back, unplug the card’s USB cable for a few seconds. If this keeps happening, connect the card straight to the Mac instead of through a hub."
        }
        return "Check that the console is on and the HDMI cable is in the card’s input. If it stays black, turn off HDCP on the console. The app cannot tell a missing signal from HDCP."
    }
}
