import CaptureContracts
import SwiftUI
import UniformTypeIdentifiers

/// A message with a symbol and a spoken kind, so colour is never the only signal.
struct Notice: View {
    enum Kind {
        case info, ok, warning, error
        var symbol: String {
            switch self {
            case .info: "info.circle"
            case .ok: "checkmark.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.octagon.fill"
            }
        }
        var color: Color {
            switch self {
            case .info: .secondary
            case .ok: .green
            case .warning: .orange
            case .error: .red
            }
        }
        var spoken: String {
            switch self {
            case .info: "Note"
            case .ok: "Passed"
            case .warning: "Warning"
            case .error: "Error"
            }
        }
    }

    let kind: Kind
    let text: String

    init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: kind.symbol).foregroundStyle(kind.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind.spoken): \(text)")
    }
}

struct EDIDFile: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct EDIDExport {
    var data: Data
    var name: String
}

extension View {
    /// One exporter per view tree; SwiftUI does not stack several reliably.
    @MainActor func edidExporter(_ item: Binding<EDIDExport?>, model: EDIDWorkshopModel) -> some View {
        fileExporter(
            isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }),
            document: item.wrappedValue.map { EDIDFile(data: $0.data) },
            contentType: .data,
            defaultFilename: item.wrappedValue?.name
        ) { result in
            if case .failure(let error) = result {
                model.fileMessage = "Could not save the file: \(EDIDText.describe(error)) Choose another folder."
            }
        }
    }
}

/// Name, modes, audio, HDR and issues of one EDID.
struct EDIDSummaryRows: View {
    let summary: EDIDSummary
    let size: Int

    var body: some View {
        LabeledContent("Display name", value: summary.name.isEmpty ? "None" : summary.name)
        LabeledContent("Manufacturer", value: summary.manufacturer.isEmpty ? "None" : summary.manufacturer)
        LabeledContent("Modes") { list(summary.modes) }
        LabeledContent("Sound") { list(summary.audio) }
        LabeledContent("HDR10", value: summary.supportsHDR10 ? "Advertised" : "Not advertised")
        LabeledContent("Size", value: "\(size) bytes")
        EDIDIssueRows(issues: summary.issues)
    }

    private func list(_ items: [String]) -> some View {
        VStack(alignment: .trailing) {
            ForEach(Array((items.isEmpty ? ["None"] : items).enumerated()), id: \.offset) { Text($0.element) }
        }
        .multilineTextAlignment(.trailing)
    }
}

struct EDIDIssueRows: View {
    let issues: [EDIDIssue]

    var body: some View {
        if issues.isEmpty {
            Notice(.ok, "No problems found")
        } else {
            ForEach(issues) { Notice($0.isFatal ? .error : .warning, "\($0.message) (byte \($0.offset))") }
        }
    }
}

struct EncoderSection: View {
    let url: URL?
    let openPage: ((URL) -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section("EDID") {
            Notice(.info, "The NDI encoder owns its EDID. Set it on the encoder, not on this Mac.")
            if let url {
                Button("Open encoder web page", systemImage: "safari") {
                    if let openPage { openPage(url) } else { openURL(url) }
                }
            }
        }
    }
}
