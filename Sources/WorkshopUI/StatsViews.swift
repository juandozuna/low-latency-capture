import CaptureContracts
import Charts
import SwiftUI

public struct StatsInspectorView: View {
    private let state: StudioState
    @State private var chosenDisplay: UInt32?

    public init(state: StudioState) { self.state = state }

    private var isPlaying: Bool { state.phase == .playing }

    public var body: some View {
        Form {
            Section("Live") {
                ForEach(StatsText.metrics(isPlaying ? state.stats.last : nil)) { metric in
                    LabeledContent(metric.label) { Text(metric.value).monospacedDigit() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(metric.label)
                        .accessibilityValue(metric.spoken)
                }
                caption(StatsText.frameAgeNote)
            }
            Section("Last 60 seconds") { charts }
            Section("Latency test") { latencyTest }
        }
        .formStyle(.grouped)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var charts: some View {
        let points = StatsText.history(state.stats)
        if points.isEmpty {
            Text("No data yet").foregroundStyle(.secondary)
        } else {
            chart("Frame age (ms)", points.map { ($0.secondsAgo, $0.frameAge) })
            let drift = points.compactMap { point in point.drift.map { (point.secondsAgo, $0) } }
            if !drift.isEmpty { chart("Clock drift (ppm)", drift) }
        }
    }

    private func chart(_ title: String, _ values: [(Double, Double)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart(Array(values.enumerated()), id: \.offset) { item in
                LineMark(x: .value("Seconds", item.element.0), y: .value(title, item.element.1))
                    .accessibilityLabel("\(Int(-item.element.0)) seconds ago")
                    .accessibilityValue(item.element.1.formatted(.number.precision(.fractionLength(1))))
            }
            .chartXScale(domain: -60.0...0.0)
            .frame(height: 80)
            .accessibilityLabel("\(title), last 60 seconds")
        }
    }

    @ViewBuilder private var latencyTest: some View {
        Text("Connect an HDMI output of this Mac to the card input. The app flashes that display and times the flash coming back through the card.")
            .fixedSize(horizontal: false, vertical: true)
        let display = StatsText.testDisplay(chosen: chosenDisplay, displays: state.displays, current: state.currentDisplayID)
        Picker("Display wired to the card", selection: Binding(get: { display }, set: { chosenDisplay = $0 })) {
            if state.displays.isEmpty { Text("No display").tag(UInt32?.none) }
            ForEach(state.displays) { Text($0.name).tag(Optional($0.id)) }
        }
        .disabled(state.latencyTest == .running)

        switch state.latencyTest {
        case .idle:
            EmptyView()
        case .running:
            ProgressView("Measuring the round trip")
        case .done(let result):
            resultRow("Median", result.medianMilliseconds)
            resultRow("Minimum", result.minimumMilliseconds)
            resultRow("Maximum", result.maximumMilliseconds)
            caption("Round trip through the display, card, USB and app, from \(result.samples) flashes.")
        case .failed(let message):
            Notice(.error, message)
        }

        if state.latencyTest == .running {
            Button("Cancel test", role: .cancel) { state.actions?.cancelLatencyTest() }
        } else {
            Button("Run latency test", systemImage: "stopwatch") {
                if let display { state.actions?.runLatencyTest(on: display) }
            }
            .disabled(!isPlaying || display == nil)
            if !isPlaying { caption("Needs a picture from the card.") }
        }
    }

    private func resultRow(_ label: String, _ value: Double) -> some View {
        LabeledContent(label) { Text(StatsText.milliseconds(value)).monospacedDigit() }
    }
}

/// Small corner readout drawn over the picture.
public struct StatsOverlayView: View {
    private let state: StudioState

    public init(state: StudioState) { self.state = state }

    public var body: some View {
        let metrics = StatsText.metrics(state.phase == .playing ? state.stats.last : nil)
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
            ForEach(metrics) { metric in
                GridRow {
                    Text(metric.label)
                    Text(metric.value).gridColumnAlignment(.trailing)
                }
            }
            Text("Frame age leaves out card and USB delay").font(.caption2).gridCellColumns(2)
        }
        .font(.caption.monospacedDigit())
        // Always light on dark: it sits on video, whatever the system appearance.
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Statistics")
        .accessibilityValue(metrics.map { "\($0.label) \($0.spoken)" }.joined(separator: ", "))
    }
}
