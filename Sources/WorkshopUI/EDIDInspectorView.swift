import CaptureContracts
import SwiftUI

public struct EDIDInspectorView: View {
    private let model: EDIDWorkshopModel
    private let openWorkshop: () -> Void
    private let openEncoderPage: ((URL) -> Void)?
    @State private var export: EDIDExport?

    /// `openEncoderPage` defaults to the system's URL handler.
    public init(model: EDIDWorkshopModel, openWorkshop: @escaping () -> Void, openEncoderPage: ((URL) -> Void)? = nil) {
        self.model = model
        self.openWorkshop = openWorkshop
        self.openEncoderPage = openEncoderPage
    }

    public var body: some View {
        Form {
            if let device = model.device {
                if case .managedByEncoder(let url) = device.edidSupport {
                    EncoderSection(url: url, openPage: openEncoderPage)
                } else {
                    content(device)
                }
            } else {
                Text("Connect a device to see its EDID.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .edidExporter($export, model: model)
    }

    @ViewBuilder private func content(_ device: DeviceDescriptor) -> some View {
        Section("Current EDID") {
            switch model.current {
            case .none:
                Text(model.hasWriteMethod ? "Not read yet" : "Can’t be read on this card").foregroundStyle(.secondary)
            case .loading:
                ProgressView("Reading EDID")
            case .failed(let message):
                Notice(.error, message)
                Button("Read again", systemImage: "arrow.clockwise") { model.reload() }
            case .loaded(let data, let summary):
                EDIDSummaryRows(summary: summary, size: data.count)
                Button("Export .bin", systemImage: "square.and.arrow.up") {
                    export = EDIDExport(data: data, name: "current-edid.bin")
                }
            }
        }
        Section {
            switch device.edidSupport {
            case .readOnly(let reason): Notice(.warning, "EDID is read-only on this card. \(reason)")
            case .experimental(_, let risk): Notice(.error, "Writing is experimental and can brick this card. \(risk)")
            default: EmptyView()
            }
            if let report = model.report {
                Notice(report.succeeded ? .ok : .error, "\(report.deviceName): \(report.message)")
            }
            if let message = model.fileMessage { Notice(.error, message) }
            Button(model.hasWriteMethod ? "Open EDID workshop" : "View EDID details", systemImage: "slider.horizontal.3", action: openWorkshop)
        }
    }
}
