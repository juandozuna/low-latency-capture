import CaptureContracts
import SwiftUI

struct ResolutionControls: View {
    let state: StudioState

    var body: some View {
        let formats = state.selectedDevice?.formats ?? []
        let current = state.video.format
        let resolutions = FormatPicker.resolutions(formats)
        let resolution = current.map { Resolution(width: $0.width, height: $0.height) }

        if formats.isEmpty {
            Hint("This device has not reported any formats.")
        } else {
            if resolutions.count == 1 {
                LabeledContent("Resolution", value: resolutions[0].label)
                Hint("This card offers one resolution.")
            } else {
                Picker("Resolution", selection: Binding(get: { resolution }, set: { choice in
                    guard let choice, let format = FormatPicker.format(for: choice, in: formats, current: current) else { return }
                    apply(format)
                })) {
                    if !resolutions.contains(where: { $0 == resolution }) {
                        Text("Choose").tag(resolution)
                    }
                    ForEach(resolutions, id: \.self) { Text($0.label).tag(Resolution?.some($0)) }
                }
            }
            if let shown = resolution ?? (resolutions.count == 1 ? resolutions.first : nil) {
                rateControl(formats: formats, resolution: shown, current: current)
            }
        }
    }

    @ViewBuilder
    private func rateControl(formats: [VideoFormat], resolution: Resolution, current: VideoFormat?) -> some View {
        let rates = FormatPicker.frameRates(formats, at: resolution)
        if rates.count == 1, current?.frameRate == rates[0] {
            LabeledContent("Frame rate", value: "\(DeviceText.number(rates[0])) fps")
            Hint("This card offers one frame rate at this resolution.")
        } else {
            Picker("Frame rate", selection: Binding(get: { current?.frameRate }, set: { rate in
                guard let rate, let format = FormatPicker.format(frameRate: rate, at: resolution, in: formats, current: current) else { return }
                apply(format)
            })) {
                if !rates.contains(where: { $0 == current?.frameRate }) {
                    Text("Choose").tag(current?.frameRate)
                }
                ForEach(rates, id: \.self) { Text("\(DeviceText.number($0)) fps").tag(Double?.some($0)) }
            }
        }
    }

    private func apply(_ format: VideoFormat) {
        state.actions?.setVideo(state.video.choosing(format))
    }
}

struct DisplayModeControls: View {
    let state: StudioState

    var body: some View {
        Picker("Display mode", selection: state.videoBinding(\.displayMode)) {
            ForEach(DisplayMode.allCases, id: \.self) { Text(DeviceText.displayMode($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        Hint(state.video.displayMode == .lowestLatency
            ? "Shows frames as they arrive. May tear."
            : "V-Sync on. No tearing, adds up to one refresh.")
        if let display = state.currentDisplay {
            LabeledContent("Display", value: "\(display.name), \(DeviceText.number(display.refreshRate)) Hz")
        }
        if state.willJudder,
           let warning = DeviceText.judderWarning(video: state.video, current: state.currentDisplay, displays: state.displays) {
            StatusLabel(severity: .warning, text: warning)
        }
    }
}

struct ScalingPicker: View {
    let state: StudioState

    var body: some View {
        Picker("Scaling", selection: state.videoBinding(\.scaling)) {
            Text("Fit").tag(ScalingMode.fit)
            Text("Fill").tag(ScalingMode.fill)
            Text("Integer").tag(ScalingMode.integer)
            Text("1:1").tag(ScalingMode.oneToOne)
        }
        .pickerStyle(.segmented)
    }
}

struct FilterPicker: View {
    let state: StudioState

    var body: some View {
        Picker("Scaling filter", selection: state.videoBinding(\.filter)) {
            Text("Sharp").tag(ScalingFilter.sharp)
            Text("Smooth").tag(ScalingFilter.smooth)
        }
        .pickerStyle(.segmented)
    }
}

struct VideoTab: View {
    let state: StudioState

    var body: some View {
        Form {
            Section("Signal") {
                ResolutionControls(state: state)
                DisplayModeControls(state: state)
            }
            Section("Picture") {
                ScalingPicker(state: state)
                FilterPicker(state: state)
                Picker("Aspect", selection: state.videoBinding(\.aspect)) {
                    Text("Source").tag(AspectOverride.source)
                    Text("16:9").tag(AspectOverride.ratio16x9)
                    Text("4:3").tag(AspectOverride.ratio4x3)
                    Text("21:9").tag(AspectOverride.ratio21x9)
                }
            }
            Section("Crop, source pixels") {
                if let format = state.video.format {
                    ForEach(CropEdge.allCases, id: \.self) { edge in cropField(edge, format: format) }
                } else {
                    Hint("Choose a resolution to crop.")
                }
            }
            Section("Colour") {
                Picker("Colour range", selection: state.videoBinding(\.range)) {
                    Text("Auto").tag(ColorRange.auto)
                    Text("Limited").tag(ColorRange.limited)
                    Text("Full").tag(ColorRange.full)
                }
                Picker("Matrix", selection: state.videoBinding(\.matrix)) {
                    Text("Auto").tag(ColorMatrix.auto)
                    Text("BT.601").tag(ColorMatrix.bt601)
                    Text("BT.709").tag(ColorMatrix.bt709)
                }
                adjustment("Brightness", \.brightness)
                adjustment("Contrast", \.contrast)
                adjustment("Saturation", \.saturation)
                Hint("These adjust the picture on the Mac.")
                Button("Reset colour adjustments") {
                    state.actions?.setVideo(state.video.resettingColorAdjustments())
                }
            }
        }
        .formStyle(.grouped)
    }

    private func cropField(_ edge: CropEdge, format: VideoFormat) -> some View {
        let value = Binding(get: { state.video.crop[keyPath: edge.keyPath] }, set: { new in
            var settings = state.video
            settings.crop[keyPath: edge.keyPath] = new
            settings.crop = settings.crop.clamped(to: format)
            state.actions?.setVideo(settings)
        })
        return LabeledContent(edge.label) {
            TextField(edge.label, value: value, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .accessibilityLabel("Crop \(edge.rawValue)")
                .accessibilityValue("\(value.wrappedValue) pixels")
            Stepper("Crop \(edge.rawValue)", value: value, in: 0...edge.limit(for: format), step: 2)
                .labelsHidden()
                .accessibilityValue("\(value.wrappedValue) pixels")
        }
    }

    private func adjustment(_ title: String, _ keyPath: WritableKeyPath<VideoSettings, Double>) -> some View {
        let value = state.video[keyPath: keyPath]
        let text = Int((value * 100).rounded())
        let shown = text > 0 ? "+\(text)" : "\(text)"
        return LabeledContent(title) {
            Slider(value: state.videoBinding(keyPath), in: -1...1) { Text(title) }
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityValue(shown)
            Text(shown).monospacedDigit().frame(width: 36, alignment: .trailing)
        }
    }
}
