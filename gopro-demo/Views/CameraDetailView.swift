import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct CameraDetailView: View {
    @ObservedObject var viewModel: CameraViewModel
    @State private var settingSelections: [SettingID: SettingOption] = [:]
    @State private var selectedMode: CaptureMode = .video
    @State private var settingOptions: [SettingID: [SettingOption]] = [:]
    @State private var showStaProvisionSheet = false
    @State private var staSSID: String = ""
    @State private var staPassword: String = ""

    private let settingOrder: [SettingID] = [.resolution, .frameRate, .lens, .bitrate, .hypersmooth]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusSection
                modeSection
                settingsSection
                controlsSection
                mediaSection
            }
            .padding()
        }
        .navigationTitle(viewModel.connectedCameraName)
        .task {
            await loadSettings()
            try? await viewModel.refreshMedia()
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button("Refresh") {
                    Task {
                        try? await viewModel.refreshMedia()
                    }
                }
            }
        }
        .sheet(isPresented: $showStaProvisionSheet) {
            provisionSheet
        }
    }

    @ViewBuilder
    private var provisionSheet: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { provisionForm }
        } else {
            NavigationView { provisionForm }
        }
    }

    private var provisionForm: some View {
        Form {
            Section("Network") {
                TextField("SSID", text: $staSSID)
                SecureField("Password", text: $staPassword)
            }
            Section {
                Button("Send to Camera") {
                    viewModel.connectSta(ssid: staSSID, password: staPassword)
                    showStaProvisionSheet = false
                }
                .disabled(staSSID.isEmpty)
            }
        }
        .navigationTitle("Provision Wi-Fi")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { showStaProvisionSheet = false }
            }
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Status")
                .font(.headline)
            Text(viewModel.cameraStateDescription)
                .font(.subheadline)
            if let battery = viewModel.cameraState.batteryPercent {
                Label("Battery: \(battery)%", systemImage: "battery.100")
                    .font(.subheadline)
            }
            if let storage = viewModel.cameraState.remainingStorage {
                Label("Storage: \(Int(storage.value)) GB left", systemImage: "internaldrive")
                    .font(.subheadline)
            }
            if viewModel.cameraState.claimedControl {
                Label("Control claimed", systemImage: "checkmark.shield")
                    .foregroundStyle(.green)
            } else {
                Button("Claim Control") {
                    viewModel.claimControl()
                }
                .buttonStyle(.borderedProminent)
            }
            if viewModel.cameraState.isApEnabled {
                if let session = viewModel.httpSession {
                    Label("Wi-Fi AP connected (\(session.baseURL.host ?? "10.5.5.9"))", systemImage: "wifi")
                        .font(.subheadline)
                } else {
                    Label("Wi-Fi AP enabled", systemImage: "wifi")
                        .font(.subheadline)
                }
            } else {
                Button("Enable Camera Wi-Fi") {
                    viewModel.enableAccessPoint()
                }
                .buttonStyle(.bordered)
            }
            Button("Provision STA Network") {
                showStaProvisionSheet = true
            }
            .buttonStyle(.bordered)
            if let message = viewModel.lastErrorMessage {
                Text(message)
                    .foregroundColor(.red)
                    .font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Capture Mode")
                .font(.headline)
            Picker("Mode", selection: $selectedMode) {
                ForEach(viewModel.availableModes) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Button("Apply Mode") {
                viewModel.update(mode: selectedMode)
            }
            .buttonStyle(.bordered)
        }
        .cardStyle()
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Key Settings")
                .font(.headline)
            ForEach(settingOrder, id: \.self) { setting in
                VStack(alignment: .leading) {
                    HStack {
                        Text(setting.displayName)
                        Spacer()
                        Text(settingSelections[setting]?.value.description ?? "-")
                            .foregroundStyle(.secondary)
                    }
                    Menu("Change") {
                        if let options = settingOptions[setting] {
                            ForEach(options) { option in
                                Button(option.value.description) {
                                    settingSelections[setting] = option
                                    viewModel.apply(setting: setting, option: option)
                                }
                            }
                        } else {
                            Button("Loading...") {}
                                .disabled(true)
                        }
                    }
                }
                Divider()
            }
        }
        .cardStyle()
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preview & Shutter")
                .font(.headline)
            Toggle("Preview Streaming", isOn: Binding(get: {
                viewModel.cameraState.isPreviewStreaming
            }, set: { value in
                if value {
                    viewModel.togglePreview()
                } else {
                    viewModel.togglePreview()
                }
            }))
            .toggleStyle(.switch)

            HStack {
                Button("Start Recording") {
                    viewModel.toggleRecording(start: true)
                }
                .buttonStyle(.borderedProminent)
                Button("Stop Recording") {
                    viewModel.toggleRecording(start: false)
                }
                .buttonStyle(.bordered)
            }
        }
        .cardStyle()
    }

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Media Library")
                .font(.headline)
            if viewModel.mediaItems.isEmpty {
                Text("No media items yet. Capture footage to populate this list.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.mediaItems) { item in
                    MediaRow(item: item,
                             downloadProgress: viewModel.downloadProgress,
                             lastDownloadedURL: viewModel.lastDownloadedURL) {
                        viewModel.download(item)
                    } onDelete: {
                        viewModel.delete(item)
                    }
                    Divider()
                }
            }
        }
        .cardStyle()
    }

    @MainActor private func loadSettings() async {
        for setting in settingOrder {
            let selectedOption = await viewModel.settingSelection(for: setting)
            let options = await viewModel.availableOptions(for: setting)
            if let selectedOption {
                settingSelections[setting] = selectedOption
            }
            settingOptions[setting] = options
        }
    }
}

private struct MediaRow: View {
    let item: MediaItem
    let downloadProgress: Double
    let lastDownloadedURL: URL?
    let onDownload: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading) {
                    Text(item.name)
                        .font(.subheadline)
                    Text("Size: \(item.sizeString) • Captured: \(item.capturedAt.formatted())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Download", action: onDownload)
                    .buttonStyle(.bordered)
            }
            if downloadProgress > 0 && downloadProgress < 1 {
                ProgressView(value: downloadProgress)
            }
            if let url = lastDownloadedURL {
                Text("File saved to: \(url.lastPathComponent)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
            .buttonStyle(.bordered)
        }
    }
}

private extension MediaItem {
    var sizeString: String {
        let formatter = MeasurementFormatter()
        formatter.unitStyle = .short
        formatter.unitOptions = .naturalScale
        return formatter.string(from: size)
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .padding()
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardBackground))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension CameraViewModel {
    var connectedCameraName: String {
        switch cameraState.status {
        case .connected(let camera):
            return camera.camera.name
        case .connecting(let camera):
            return camera.name
        default:
            return "Camera"
        }
    }

    var cameraStateDescription: String {
        switch cameraState.status {
        case .disconnected:
            return "Disconnected"
        case .scanning:
            return "Scanning for cameras"
        case .connecting(let camera):
            return "Connecting to \(camera.name)..."
        case .connected(let camera):
            return "Connected • FW \(camera.firmwareVersion)"
        case .busy(let reason):
            return "Busy: \(reason)"
        case .encoding:
            return "Recording"
        }
    }
}

private extension Color {
    static var cardBackground: Color {
        #if os(iOS)
        Color(UIColor.secondarySystemBackground)
        #else
        Color(NSColor.windowBackgroundColor)
        #endif
    }
}
