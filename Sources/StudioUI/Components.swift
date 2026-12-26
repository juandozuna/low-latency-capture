import CaptureContracts
import SwiftUI

extension Severity {
    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .ok: return .green
        case .warning: return .orange
        case .bad: return .red
        }
    }

    var symbol: String {
        switch self {
        case .neutral: return "circle"
        case .ok: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .bad: return "xmark.circle"
        }
    }
}

/// Icon and words, so meaning never rests on colour. The text keeps the primary colour for contrast.
struct StatusLabel: View {
    let severity: Severity
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: severity.symbol).foregroundStyle(severity.color)
        }
        .font(.callout)
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension StudioState {
    /// Views never write settings directly, so the engines hear about every change.
    func videoBinding<T>(_ keyPath: WritableKeyPath<VideoSettings, T>) -> Binding<T> {
        Binding(get: { self.video[keyPath: keyPath] }, set: {
            var settings = self.video
            settings[keyPath: keyPath] = $0
            self.actions?.setVideo(settings)
        })
    }

    func audioBinding<T>(_ keyPath: WritableKeyPath<AudioSettings, T>) -> Binding<T> {
        Binding(get: { self.audio[keyPath: keyPath] }, set: {
            var settings = self.audio
            settings[keyPath: keyPath] = $0
            self.actions?.setAudio(settings)
        })
    }

    var volumeBinding: Binding<Double> {
        Binding(get: { self.audio.volume }, set: {
            var settings = self.audio
            settings.volume = $0
            settings.isMuted = false
            self.actions?.setAudio(settings)
        })
    }
}

struct MuteButton: View {
    let state: StudioState

    var body: some View {
        Button {
            state.actions?.setAudio(state.audio.togglingMute())
        } label: {
            Label(state.audio.isMuted ? "Unmute" : "Mute",
                  systemImage: state.audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .help(state.audio.isMuted ? "Unmute (M)" : "Mute (M)")
        .accessibilityValue(state.audio.isMuted ? "Muted" : "Sound on")
    }
}

struct VolumeSlider: View {
    let state: StudioState

    var body: some View {
        Slider(value: state.volumeBinding, in: 0...1) { Text("Volume") }
            .labelsHidden()
            .accessibilityLabel("Volume")
            .accessibilityValue(state.audio.volumeText)
    }
}
