import Foundation
import Combine
import SwiftUI

@MainActor
final class CameraViewModel: ObservableObject {
    @Published var discoveredCameras: [DiscoveredCamera] = []
    @Published var cameraState: CameraState = CameraState(status: .disconnected,
                                                          claimedControl: false,
                                                          remainingStorage: nil,
                                                          batteryPercent: nil,
                                                          isApEnabled: false,
                                                          isPreviewStreaming: false)
    @Published var mediaItems: [MediaItem] = []
    @Published var isLoading: Bool = false
    @Published var lastErrorMessage: String?
    @Published var downloadProgress: Double = 0
    @Published var lastDownloadedURL: URL?
    @Published var httpSession: HttpSession?

    let availableModes: [CaptureMode] = CaptureMode.allCases

    private let sdk: GoProSDK
    private var cancellables: Set<AnyCancellable> = []

    init(sdk: GoProSDK? = nil) {
        let resolvedSDK = sdk ?? GoProSDKImpl.shared
        self.sdk = resolvedSDK
        resolvedSDK.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.cameraState = state
            }
            .store(in: &cancellables)
        resolvedSDK.discoveredCamerasPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cameras in
                self?.discoveredCameras = cameras
            }
            .store(in: &cancellables)
    }

    func scan(filter: ScanFilter? = nil) {
        if case .scanning = cameraState.status {
            return
        }
        discoveredCameras = []
        isLoading = true
        Task {
            do {
                let cameras = try await sdk.scan(filter: filter)
                discoveredCameras = cameras
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    func stopScan() {
        sdk.stopScan()
    }

    func connect(to camera: DiscoveredCamera) {
        sdk.stopScan()
        isLoading = true
        Task {
            do {
                _ = try await sdk.connect(to: camera)
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    func claimControl() {
        Task {
            do {
                try await sdk.claimControl()
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func enableAccessPoint() {
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let session = try await sdk.enableApAndConnect()
                httpSession = session
                try? await refreshMedia()
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func connectSta(ssid: String, password: String) {
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                try await sdk.connectSta(ssid: ssid, password: password)
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func togglePreview() {
        Task {
            do {
                if cameraState.isPreviewStreaming {
                    try await sdk.stopPreview()
                } else {
                    try await sdk.startPreview()
                }
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func update(mode: CaptureMode) {
        Task {
            do {
                try await sdk.setMode(mode)
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func toggleRecording(start: Bool) {
        Task {
            do {
                try await sdk.shutter(start: start)
                if !start {
                    try await refreshMedia()
                }
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func apply(setting id: SettingID, option: SettingOption) {
        Task {
            do {
                try await sdk.setSetting(id, option: option)
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func settingSelection(for id: SettingID) async -> SettingOption? {
        do {
            return try await sdk.getSettingOption(id)
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    func availableOptions(for id: SettingID) async -> [SettingOption] {
        await sdk.availableOptions(for: id)
    }

    @discardableResult
    func refreshMedia() async throws -> [MediaItem] {
        let items = try await sdk.fetchMediaList()
        mediaItems = items
        return items
    }

    func download(_ item: MediaItem) {
        downloadProgress = 0
        lastDownloadedURL = nil
        Task {
            do {
                let url = try await sdk.download(item) { [weak self] progress in
                    Task { @MainActor in
                        self?.downloadProgress = progress
                    }
                }
                lastDownloadedURL = url
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    func delete(_ item: MediaItem) {
        Task {
            do {
                try await sdk.delete(item)
                try await refreshMedia()
                lastErrorMessage = nil
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }
}
