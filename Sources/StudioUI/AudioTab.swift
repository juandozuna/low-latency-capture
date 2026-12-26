import CaptureContracts
import SwiftUI

struct OutputPicker: View {
    let state: StudioState

    var body: some View {
        let outputs = state.audioDevices.filter { $0.outputChannels > 0 }
        Picker("Output", selection: state.audioBinding(\.outputUID)) {
            Text("System default").tag(String?.none)
            ForEach(outputs) { Text("\($0.name) (\($0.outputChannels) ch)").tag(String?.some($0.uid)) }
            if let uid = state.audio.outputUID, !outputs.contains(where: { $0.uid == uid }) {
                Text("Unavailable device").tag(String?.some(uid))
            }
        }
    }
}

/// Detected format, and what to do when it cannot be played.
struct AudioFormatRows: View {
    let state: StudioState

    var body: some View {
        LabeledContent("Detected", value: DeviceText.audioFormat(state.audioStatus.format))
        if let explanation = DeviceText.unsupportedExplanation(state.audioStatus.format) {
            StatusLabel(severity: .bad, text: explanation)
        }
    }
}

struct AudioTab: View {
    let state: StudioState

    private var device: DeviceDescriptor? { state.selectedDevice }

    var body: some View {
        Form {
            if state.microphonePermission == .denied || state.microphonePermission == .notDetermined {
                Section { MicrophoneNotice(state: state) }
            }
            if let error = state.audioError {
                Section { StatusLabel(severity: .bad, text: error) }
            }
            Section("Routing") {
                inputControl
                OutputPicker(state: state)
                LabeledContent("Volume") {
                    VolumeSlider(state: state)
                    Text(state.audio.volumeText).monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                Toggle("Mute", isOn: state.audioBinding(\.isMuted))
            }
            Section("Timing") {
                bufferPicker
                if state.audioStatus.isRunning, state.audioStatus.bufferFrames > state.audio.bufferFrames {
                    StatusLabel(severity: .warning, text: "An audio device only accepts \(state.audioStatus.bufferFrames) frames, so sound has more delay than chosen.")
                }
                offsetSlider
                Hint("Positive values delay the sound. Video is never delayed.")
            }
            Section("Format") {
                AudioFormatRows(state: state)
                if let note = DeviceText.stereoOnlyNote(device) {
                    Hint(note)
                }
                if let warning = DeviceText.inputGainWarning(state.audioStatus, isUSB: device?.kind == .usb) {
                    StatusLabel(severity: .warning, text: warning)
                }
                if device?.warnings.contains(.noAudioDevice) == true {
                    StatusLabel(severity: .warning, text: "No HDMI audio input was found for this card.")
                }
                Picker("Downmix", selection: state.audioBinding(\.downmix)) {
                    Text("Auto").tag(DownmixMode.auto)
                    Text("Stereo").tag(DownmixMode.stereo)
                    Text("Off").tag(DownmixMode.off)
                }
                .pickerStyle(.segmented)
                if let warning = downmixWarning {
                    StatusLabel(severity: .warning, text: warning)
                }
            }
            Section("Levels") {
                Meters(status: state.audioStatus)
            }
            Section("Status") {
                LabeledContent("Audio latency", value: state.audioStatus.isRunning
                    ? "\(state.audioStatus.latencyMilliseconds.formatted(.number.precision(.fractionLength(1)))) ms"
                    : "Not playing")
                LabeledContent("Underruns", value: "\(state.audioStatus.underruns)")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var inputControl: some View {
        if device?.kind == .ndi {
            LabeledContent("Input", value: "Carried in the NDI stream")
        } else {
            let inputs = state.audioDevices.filter { $0.inputChannels > 0 }
            Picker("Input", selection: state.audioBinding(\.inputUID)) {
                Text("Paired with the card").tag(String?.none)
                ForEach(inputs) { Text("\($0.name) (\($0.inputChannels) ch)").tag(String?.some($0.uid)) }
                if let uid = state.audio.inputUID, !inputs.contains(where: { $0.uid == uid }) {
                    Text("Unavailable device").tag(String?.some(uid))
                }
            }
        }
    }

    private var inputDevice: AudioDevice? {
        let uid = state.audio.inputUID ?? device?.audioDeviceUID
        return state.audioDevices.first { $0.uid == uid }
    }

    private var outputDevice: AudioDevice? {
        state.audioDevices.first { $0.uid == state.audio.outputUID }
    }

    private var bufferPicker: some View {
        let rate = state.audioStatus.sampleRate > 0 ? state.audioStatus.sampleRate : (inputDevice?.sampleRate ?? 0)
        let sizes = BufferSizes.choices(input: inputDevice, output: outputDevice, current: state.audio.bufferFrames)
        return Picker("Buffer size", selection: state.audioBinding(\.bufferFrames)) {
            ForEach(sizes, id: \.self) { Text(BufferSizes.label(frames: $0, sampleRate: rate)).tag($0) }
        }
    }

    private var offsetSlider: some View {
        let ms = Int(state.audio.offsetMilliseconds.rounded())
        let text = ms > 0 ? "+\(ms) ms" : "\(ms) ms"
        return LabeledContent("A/V offset") {
            Slider(value: state.audioBinding(\.offsetMilliseconds), in: -100...100) { Text("A/V offset") }
                .labelsHidden()
                .accessibilityLabel("A/V offset")
                .accessibilityValue(text)
            Text(text).monospacedDigit().frame(width: 56, alignment: .trailing)
        }
    }

    private var downmixWarning: String? {
        guard state.audio.downmix == .off, let output = outputDevice,
              Meter.activeChannels(state.audioStatus) > output.outputChannels else { return nil }
        return "\(output.name) has \(output.outputChannels) channels. The other channels are not heard while downmix is off."
    }
}

struct Meters: View {
    let status: AudioStatus

    var body: some View {
        let active = Meter.activeChannels(status)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(Meter.labels.enumerated()), id: \.offset) { index, label in
                let isActive = index < active
                let peak = isActive && index < status.peaks.count ? status.peaks[index] : 0
                VStack(spacing: 4) {
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Meter.decibels(peak) > -3 ? Color.red : Color.green)
                                .frame(height: proxy.size.height * Meter.level(peak))
                        }
                    }
                    .frame(width: 12, height: 80)
                    Text(label).font(.caption)
                    Text(isActive ? (Meter.decibels(peak) > -3 ? "Peak" : "On") : "Off")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Channel \(label)")
                .accessibilityValue(isActive ? Meter.valueText(peak) : "Not in this format")
            }
        }
    }
}
