import CaptureContracts
import SwiftUI
import UniformTypeIdentifiers

public struct EDIDWorkshopView: View {
    @Bindable private var model: EDIDWorkshopModel
    private let close: () -> Void
    private let openEncoderPage: ((URL) -> Void)?
    @State private var export: EDIDExport?
    @State private var importing = false

    /// `openEncoderPage` defaults to the system's URL handler.
    public init(model: EDIDWorkshopModel, close: @escaping () -> Void, openEncoderPage: ((URL) -> Void)? = nil) {
        self.model = model
        self.close = close
        self.openEncoderPage = openEncoderPage
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form { sections }
                .formStyle(.grouped)
        }
        .interactiveDismissDisabled(model.isWriting)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): model.importEDID(from: url)
            case .failure(let error):
                model.fileMessage = "Could not open the file: \(EDIDText.describe(error)) Choose another file."
            }
        }
        .edidExporter($export, model: model)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("EDID workshop").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("\(model.device?.name ?? "No device"). The EDID tells the console which modes and sound formats to send.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            Button("Back to picture", systemImage: "xmark", action: close)
                .keyboardShortcut(.cancelAction)
                .disabled(!model.canClose)
                .help(model.canClose ? "Close the workshop" : "Wait for the write to end")
        }
        .padding(16)
    }

    @ViewBuilder private var sections: some View {
        if model.deviceChangedDuringWrite {
            Section { Notice(.warning, "The card was unplugged or another device was chosen during the write. Waiting for the write to end.") }
        }
        if let report = model.report { reportSection(report) }
        if let device = model.device {
            if case .managedByEncoder(let url) = device.edidSupport {
                EncoderSection(url: url, openPage: openEncoderPage)
            } else {
                accessSection(device)
                if model.writeAllowed, model.report == nil || model.report?.deviceID == device.id { flowSection(device) }
                if model.canChangeProposal { proposalSection }
                currentSection
                backupsSection
            }
        } else if model.report == nil {
            Section { Text("Connect a device to use the workshop.").foregroundStyle(.secondary) }
        }
    }

    // MARK: Sections

    @ViewBuilder private func accessSection(_ device: DeviceDescriptor) -> some View {
        switch device.edidSupport {
        case .readOnly(let reason):
            Section {
                Notice(.warning, "EDID is read-only on this card. \(reason)")
                Text("You can still build, check and export an EDID file. To change modes now, set them on the console.")
            }
        case .experimental(_, let risk):
            Section("Experimental writing") {
                Notice(.error, risk)
                ForEach(EDIDText.experimentalWarnings, id: \.self) { Notice(.warning, $0) }
                Text("While this is off, the app does not touch the card's memory. Reading and writing all of it can take several minutes.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Enable experimental EDID writing", isOn: $model.experimentalEnabled)
                    .toggleStyle(.switch)
                    .disabled(model.activity != .idle || model.step != .backup)
            }
        default:
            EmptyView()
        }
    }

    private func flowSection(_ device: DeviceDescriptor) -> some View {
        Section {
            StepIndicator(step: model.displayedStep, failed: model.report?.succeeded == false)
            if model.report == nil {
                switch model.step {
                case .backup: backupStep
                case .review: reviewStep
                case .confirm: confirmStep(device)
                case .writing, .verified: writingStep
                }
            }
        }
    }

    @ViewBuilder private var backupStep: some View {
        Text("A backup of the card is required before writing.")
        if let problem = model.problem { Notice(.error, problem) }
        if model.activity == .backingUp {
            ProgressView("Backing up")
        } else {
            Button("Back up EDID", systemImage: "externaldrive.badge.plus") { Task { await model.backUp() } }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canBackUp)
        }
    }

    @ViewBuilder private var reviewStep: some View {
        Text("Backup saved. Choose the new EDID below and review the byte changes.")
        if model.proposal?.changes?.isEmpty == true {
            Notice(.info, "No bytes differ from the current EDID. There is nothing to write.")
        }
        Button("Continue", systemImage: "arrow.right") { model.continueToConfirm() }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canContinue)
    }

    @ViewBuilder private func confirmStep(_ device: DeviceDescriptor) -> some View {
        LabeledContent("Card", value: device.usb.map { "\(device.name) (\($0.label))" } ?? device.name)
        if let backup = model.restoreCandidate {
            LabeledContent("Restore backup from", value: backup.date.formatted(date: .abbreviated, time: .shortened))
        } else if let proposal = model.proposal {
            LabeledContent("New EDID", value: proposal.fileName ?? "\(EDIDText.name(model.choice.preset)), \(EDIDText.name(model.choice.audio))")
            LabeledContent("Bytes changed", value: "\(proposal.changes?.count ?? 0)")
            ForEach(model.capabilityWarnings, id: \.self) { Notice(.warning, $0) }
        }
        Notice(.warning, "Do not unplug the card or quit the app while writing.")
        if model.experimentalRisk != nil {
            ForEach(EDIDText.experimentalWarnings, id: \.self) { Notice(.warning, $0) }
            Text("This card can be bricked. Type WRITE to continue.")
            TextField("Type WRITE", text: $model.typedConfirmation)
                .autocorrectionDisabled()
                .accessibilityHint("Type the word WRITE in capitals to enable the button")
        }
        HStack {
            Button(model.restoreCandidate == nil ? "Write EDID" : "Restore backup") { Task { await model.write() } }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canWrite)
            Button("Cancel") { model.cancelConfirm() }
        }
    }

    @ViewBuilder private var writingStep: some View {
        if case .writing(let progress) = model.activity {
            ProgressView(value: progress) { Text("Writing to the card") } currentValueLabel: {
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            .accessibilityLabel("Write progress")
            .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
            Notice(.warning, model.isFlashCard ? "Do not unplug the card or let the Mac sleep." : EDIDText.keepPlugged)
        }
    }

    private func reportSection(_ report: EDIDWriteReport) -> some View {
        Section(report.keepPlugged ? "Do not unplug the card"
                    : report.succeeded ? (report.isRestore ? "Backup restored" : "EDID written")
                                       : (report.isRestore ? "Restore failed" : "Write failed")) {
            Notice(report.succeeded ? .ok : .error, report.message)
            LabeledContent("Card", value: report.deviceName)
            HStack {
                if let backup = report.restore {
                    Button("Restore backup") { model.requestRestore(backup) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canRestoreFromReport)
                }
                // Restore is the only action offered while it can still save the card.
                if !(report.keepPlugged && model.canRestoreFromReport) {
                    Button(report.succeeded ? "Make another change" : "Start over") { model.startOver() }
                }
            }
            if report.restore != nil, !model.canRestoreFromReport {
                Text("To restore, plug \(report.deviceName) in again and, for an experimental card, enable writing.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var proposalSection: some View {
        Section("New EDID") {
            Picker("Preset", selection: Binding(get: { model.choice.preset },
                                                set: { model.choose(EDIDChoice(preset: $0, audio: model.choice.audio)) })) {
                ForEach(EDIDPreset.allCases, id: \.self) { Text(EDIDText.name($0)).tag($0) }
            }
            Picker("Audio", selection: Binding(get: { model.choice.audio },
                                               set: { model.choose(EDIDChoice(preset: model.choice.preset, audio: $0)) })) {
                ForEach(EDIDAudioCapability.allCases, id: \.self) { Text(EDIDText.name($0)).tag($0) }
            }
            if let name = model.proposal?.fileName {
                LabeledContent("Imported file", value: name)
                Button("Use the preset instead") { model.usePreset() }
            }
            ForEach(model.capabilityWarnings, id: \.self) { Notice(.warning, $0) }
            if let error = model.proposalError { Notice(.error, error) }
            if let message = model.fileMessage { Notice(.error, message) }
            if let proposal = model.proposal {
                EDIDIssueRows(issues: proposal.summary.issues)
                if model.current == .loading {
                    ProgressView("Reading the current EDID to compare")
                } else {
                    DiffTable(changes: proposal.changes)
                }
            }
            HStack {
                Button("Import .bin", systemImage: "square.and.arrow.down") { importing = true }
                Button("Export new .bin", systemImage: "square.and.arrow.up") {
                    if let data = model.proposal?.data { export = EDIDExport(data: data, name: "new-edid.bin") }
                }
                .disabled(model.proposal == nil)
            }
        }
    }

    private var currentSection: some View {
        Section("Current EDID") {
            switch model.current {
            case .none:
                Text(model.hasWriteMethod ? "Not read yet" : "Can’t be read on this card").foregroundStyle(.secondary)
            case .loading:
                ProgressView("Reading EDID")
            case .failed(let message):
                Notice(.error, message)
                Button("Read again", systemImage: "arrow.clockwise") { model.reload() }
                    .disabled(model.activity != .idle)
            case .loaded(let data, let summary):
                EDIDSummaryRows(summary: summary, size: data.count)
                Button("Export .bin", systemImage: "square.and.arrow.up") {
                    export = EDIDExport(data: data, name: "current-edid.bin")
                }
            }
        }
    }

    private var backupsSection: some View {
        Section("Backups") {
            if !model.damagedBackups.isEmpty {
                Notice(.warning, "These backup files can't be read or restored: \(model.damagedBackups.joined(separator: ", "))")
            }
            if model.backups.isEmpty {
                Text("No backups yet").foregroundStyle(.secondary)
            }
            ForEach(model.backups) { backup in
                let date = backup.date.formatted(date: .abbreviated, time: .shortened)
                LabeledContent {
                    Button("Export .bin") { export = EDIDExport(data: backup.edid, name: "backup-edid.bin") }
                        .accessibilityLabel("Export backup from \(date)")
                    if model.writeAllowed {
                        Button("Restore") { model.requestRestore(backup) }
                            .disabled(!model.canRestore)
                            .accessibilityLabel("Restore backup from \(date)")
                    }
                } label: {
                    Text(date)
                    Text(backup.deviceLabel)
                }
            }
        }
    }
}

struct StepIndicator: View {
    let step: EDIDWriteStep
    let failed: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { items }
            VStack(alignment: .leading, spacing: 4) { items }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress through the write")
        .accessibilityValue("Step \(index + 1) of \(EDIDWriteStep.allCases.count), \(EDIDText.stepName(step, failed: failed))")
    }

    private var index: Int { EDIDWriteStep.allCases.firstIndex(of: step) ?? 0 }

    private var items: some View {
        ForEach(Array(EDIDWriteStep.allCases.enumerated()), id: \.element) { position, item in
            Label(EDIDText.stepName(item, failed: failed), systemImage: symbol(position, item))
                .fontWeight(position == index ? .semibold : .regular)
                .foregroundStyle(position <= index ? .primary : .secondary)
                .fixedSize()
        }
    }

    private func symbol(_ position: Int, _ item: EDIDWriteStep) -> String {
        if position < index { return "checkmark.circle.fill" }
        if position > index { return "circle" }
        if item == .verified { return failed ? "xmark.octagon.fill" : "checkmark.seal.fill" }
        return "arrow.right.circle.fill"
    }
}

struct DiffTable: View {
    let changes: [ByteChange]?

    var body: some View {
        if let changes {
            Text(changes.count == 1 ? "1 byte changes" : "\(changes.count) bytes change").monospacedDigit()
            if !changes.isEmpty {
                Table(changes) {
                    TableColumn("Offset") { cell(EDIDText.offset($0.offset)) }
                    TableColumn("Before") { cell(EDIDText.hex($0.before)) }
                    TableColumn("After") { cell(EDIDText.hex($0.after)) }
                }
                .frame(height: min(CGFloat(changes.count) * 24 + 32, 240))
                .accessibilityLabel("Byte differences")
            }
        } else {
            Notice(.info, "The current EDID could not be read, so the changes cannot be shown.")
        }
    }

    private func cell(_ text: String) -> some View {
        Text(text).font(.body.monospaced()).textSelection(.enabled)
    }
}
