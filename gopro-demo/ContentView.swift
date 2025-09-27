import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = CameraViewModel()

    var body: some View {
        Group {
            if #available(iOS 16.0, *) {
                NavigationStack {
                    mainList
                }
            } else {
                NavigationView {
                    mainList
                }
            }
        }
    }

    private var mainList: some View {
        List {
            connectionSection
            discoveredCamerasSection
            if viewModel.isConnected {
                Section("Actions") {
                    NavigationLink(destination: CameraDetailView(viewModel: viewModel)) {
                        Label("Open Camera Dashboard", systemImage: "camera.fill")
                    }
                }
            }
        }
        .overlay(loadingOverlay)
        .navigationTitle("OpenGoPro Demo")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button(action: {
                    if viewModel.isScanning {
                        viewModel.stopScan()
                    } else {
                        viewModel.scan()
                    }
                }) {
                    if viewModel.isScanning {
                        Label("Stop", systemImage: "stop.circle")
                    } else {
                        Label("Scan", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                .disabled(viewModel.isLoading && !viewModel.isScanning)
            }
        }
        .task {
            if viewModel.discoveredCameras.isEmpty {
                viewModel.scan()
            }
        }
    }

    private var connectionSection: some View {
        Section("Connection") {
            Text(viewModel.cameraStateSummary)
            if !viewModel.isConnected {
                Text("Launch a scan to discover nearby GoPro cameras.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let error = viewModel.lastErrorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.footnote)
            }
        }
    }

    private var discoveredCamerasSection: some View {
        Section("Discovered Cameras") {
            if viewModel.discoveredCameras.isEmpty {
                Text("No cameras found yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.discoveredCameras) { camera in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(camera.name)
                                .font(.headline)
                            Text(camera.model.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Connect") {
                            viewModel.connect(to: camera)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    private var loadingOverlay: some View {
        Group {
            if viewModel.isLoading {
                ProgressView(viewModel.isScanning ? "Scanning..." : "Working...")
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

private extension CameraViewModel {
    var isScanning: Bool {
        if case .scanning = cameraState.status {
            return true
        }
        return false
    }

    var isConnected: Bool {
        if case .connected = cameraState.status {
            return true
        }
        if case .encoding = cameraState.status {
            return true
        }
        return false
    }

    var cameraStateSummary: String {
        switch cameraState.status {
        case .disconnected:
            return "Disconnected"
        case .scanning:
            return "Scanning..."
        case .connecting(let camera):
            return "Connecting to \(camera.name)"
        case .connected(let camera):
            return "Connected to \(camera.camera.name)"
        case .busy(let reason):
            return "Busy: \(reason)"
        case .encoding:
            return "Recording in progress"
        }
    }
}
