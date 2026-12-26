import CaptureContracts
import SwiftUI

struct Sidebar: View {
    let state: StudioState

    @State private var isNaming = false
    @State private var newName = ""
    @State private var profileToDelete: DeviceProfile?

    var body: some View {
        List(selection: Binding(get: { state.selectedDeviceID }, set: { id in
            if let id, id != state.selectedDeviceID { state.actions?.select(id) }
        })) {
            Section {
                ForEach(state.devices) { device in
                    DeviceRow(device: device, status: DeviceText.status(of: device.id, selected: state.selectedDeviceID, phase: state.phase))
                        .tag(device.id)
                }
                if case .unplugged(let name) = state.phase, state.selectedDevice == nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.headline)
                        StatusLabel(severity: .bad, text: "Unplugged, waiting")
                    }
                } else if state.devices.isEmpty {
                    Text("No devices found.").foregroundStyle(.secondary)
                }
                if let note = state.sourcesNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            } header: {
                HStack {
                    Text("Devices")
                    Spacer()
                    if state.isScanning {
                        ProgressView().controlSize(.small).accessibilityLabel("Scanning")
                    }
                    Button { state.actions?.rescan() } label: {
                        Label("Rescan", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .disabled(state.isScanning)
                    .help("Rescan")
                }
            }

            if state.selectedDevice != nil {
                Section("Profiles for this device") {
                    ForEach(state.profiles) { profile in profileRow(profile) }
                    Button("Save profile…") {
                        newName = ""
                        isNaming = true
                    }
                    if let active = state.profiles.first(where: { $0.id == state.activeProfileID }) {
                        Button("Delete profile…") { profileToDelete = active }
                    }
                    Button("Reset to defaults") { state.actions?.resetToDefaults() }
                }
            }
        }
        .alert("Save profile", isPresented: $isNaming) {
            TextField("Profile name", text: $newName)
            Button("Save profile") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                state.actions?.saveProfile(named: name)
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Stores the video and audio settings for this device.")
        }
        .confirmationDialog("Delete the profile “\(profileToDelete?.name ?? "")”?",
                            isPresented: Binding(get: { profileToDelete != nil }, set: { if !$0 { profileToDelete = nil } }),
                            presenting: profileToDelete) { profile in
            Button("Delete profile", role: .destructive) { state.actions?.deleteProfile(profile.id) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func profileRow(_ profile: DeviceProfile) -> some View {
        let isActive = profile.id == state.activeProfileID
        return Button {
            state.actions?.selectProfile(profile.id)
        } label: {
            HStack {
                Text(profile.name)
                Spacer()
                if isActive { Image(systemName: "checkmark") }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .contextMenu {
            Button("Delete profile…", role: .destructive) { profileToDelete = profile }
        }
    }
}

struct DeviceRow: View {
    let device: DeviceDescriptor
    let status: Status

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(device.name).font(.headline).lineLimit(2)
            Group {
                Text([device.usb?.label, DeviceText.linkSpeed(device)].compactMap { $0 }.joined(separator: " · "))
                Text("Wire format: \(DeviceText.wireFormat(device))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            StatusLabel(severity: status.severity, text: status.text)
            ForEach(DeviceText.warnings(device), id: \.self) { StatusLabel(severity: .warning, text: $0) }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
