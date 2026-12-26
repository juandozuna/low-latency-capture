import CaptureContracts
import SwiftUI

struct StageAction {
    var title: String
    var run: () -> Void
}

/// What covers the picture in each phase. Nothing at all while playing.
struct StageOverlay: View {
    let state: StudioState

    var body: some View {
        switch state.phase {
        case .playing:
            EmptyView()
        case .noDevice:
            StageCard(symbol: "cable.connector", title: "No capture card found",
                      message: "Plug in a USB capture card, or turn on an NDI source. It appears here by itself.",
                      isBusy: state.isScanning,
                      primary: StageAction(title: "Rescan") { state.actions?.rescan() })
        case .cameraPermission(.denied):
            StageCard(symbol: "video.slash", title: "Camera access is off",
                      message: "Turn on Low Latency Capture under Privacy & Security, Camera.",
                      primary: StageAction(title: "Open System Settings") { state.actions?.openSystemSettings(for: .camera) },
                      secondary: StageAction(title: "Check again") { state.actions?.retry() })
        case .cameraPermission(.notDetermined), .cameraPermission(.unknown):
            StageCard(symbol: "video", title: "Camera access needed",
                      message: "macOS treats capture cards as cameras. Allow access to see the picture.",
                      primary: StageAction(title: "Allow camera access") { state.actions?.requestCameraPermission() })
        case .cameraPermission(.granted), .connecting:
            StageCard(symbol: "cable.connector", title: "Connecting", message: "Opening the capture device.", isBusy: true)
        case .noPicture:
            StageCard(symbol: "tv", title: "No picture",
                      message: "Check that the console is on and the HDMI cable is in the card’s input. If it stays black, turn off HDCP on the console. The app cannot tell a missing signal from HDCP.",
                      primary: StageAction(title: "Rescan") { state.actions?.rescan() })
        case .unplugged(let name):
            StageCard(symbol: "cable.connector.slash", title: "Card unplugged",
                      message: "Plug \(name) back in. The picture resumes by itself.", isBusy: true)
        case .inUseElsewhere(let current):
            StageCard(symbol: "exclamationmark.triangle", title: "Another app is using this card",
                      message: "It changed the card to \(DeviceText.format(current)). Use your format to take it back, or quit that app.",
                      primary: StageAction(title: "Use my format") { state.actions?.reclaimFormat() })
        case .failed(let message):
            StageCard(symbol: "xmark.circle", title: "Capture failed", message: message,
                      primary: StageAction(title: "Retry") { state.actions?.retry() })
        }
    }
}

struct StageCard: View {
    let symbol: String
    let title: String
    let message: String
    var isBusy = false
    var primary: StageAction?
    var secondary: StageAction?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isBusy {
                ProgressView().controlSize(.small).accessibilityLabel("Working")
            }
            if primary != nil || secondary != nil {
                HStack {
                    if let secondary { Button(secondary.title, action: secondary.run) }
                    if let primary { Button(primary.title, action: primary.run).buttonStyle(.borderedProminent) }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .padding(16)
    }
}

struct MicrophoneNotice: View {
    let state: StudioState

    var body: some View {
        if state.microphonePermission == .denied {
            StatusLabel(severity: .warning, text: "Microphone access is off, so there is no sound.")
            Button("Open System Settings") { state.actions?.openSystemSettings(for: .microphone) }
        } else {
            StatusLabel(severity: .warning, text: "Allow microphone access to hear the card. macOS treats its sound as a microphone.")
            Button("Allow microphone access") { state.actions?.requestMicrophonePermission() }
        }
    }
}

struct MicrophoneBanner: View {
    let state: StudioState
    @State private var isDismissed = false

    var body: some View {
        if !isDismissed, needsAccess {
            HStack(spacing: 8) {
                MicrophoneNotice(state: state)
                Button { isDismissed = true } label: {
                    Label("Play without sound", systemImage: "xmark").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Play without sound")
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .padding(12)
        }
    }

    private var needsAccess: Bool {
        switch state.phase {
        case .noDevice, .cameraPermission: return false
        default: return state.microphonePermission == .denied || state.microphonePermission == .notDetermined
        }
    }
}
