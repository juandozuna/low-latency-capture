import CaptureContracts
import SwiftUI

enum InspectorTab: String, CaseIterable {
    case video = "Video", audio = "Audio", edid = "EDID", stats = "Stats"
}

struct InspectorPanel<EDID: View, Stats: View>: View {
    let state: StudioState
    @Binding var tab: InspectorTab
    let edid: EDID
    let stats: Stats

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector tab", selection: $tab) {
                ForEach(InspectorTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            Group {
                if state.selectedDevice == nil {
                    Text("Connect a device to change its settings.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                } else {
                    switch tab {
                    case .video: VideoTab(state: state)
                    case .audio: AudioTab(state: state)
                    case .edid: edid
                    case .stats: stats
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
