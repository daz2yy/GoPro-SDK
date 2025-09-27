import Foundation
import Combine

@MainActor
final class MockGoProSDK: GoProSDK {
    private let stateSubject: CurrentValueSubject<CameraState, Never>
    private var connectedCamera: ConnectedCamera?
    private var claimedControl = false
    private var isPreviewStreaming = false
    private var settingsStore: [SettingID: SettingValue]
    private var mediaItems: [MediaItem]
    private var scanContinuation: CheckedContinuation<[DiscoveredCamera], Error>?
    private var pendingScanResults: [DiscoveredCamera] = []
    private var stateBeforeScan: CameraState?
    private let discoveredCamerasSubject: CurrentValueSubject<[DiscoveredCamera], Never>

    init(initialCamera: ConnectedCamera? = nil) {
        let initialState = CameraState(status: .disconnected,
                                       claimedControl: false,
                                       remainingStorage: initialCamera?.storageRemaining,
                                       batteryPercent: initialCamera?.batteryPercent,
                                       isApEnabled: false,
                                       isPreviewStreaming: false)
        self.settingsStore = [
            .resolution: .text("5.3K"),
            .frameRate: .int(60),
            .lens: .text("Linear"),
            .bitrate: .text("High"),
            .hypersmooth: .bool(true)
        ]
        self.mediaItems = MockGoProSDK.generateMediaItems()
        self.stateSubject = CurrentValueSubject(initialState)
        self.discoveredCamerasSubject = CurrentValueSubject([])
        self.connectedCamera = initialCamera
    }

    var statePublisher: AnyPublisher<CameraState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    var discoveredCamerasPublisher: AnyPublisher<[DiscoveredCamera], Never> {
        discoveredCamerasSubject.eraseToAnyPublisher()
    }

    func scan(filter: ScanFilter?) async throws -> [DiscoveredCamera] {
        guard scanContinuation == nil else { throw GoProError.cameraBusy }

        stateBeforeScan = stateSubject.value
        stateSubject.send(CameraState(status: .scanning,
                                      claimedControl: claimedControl,
                                      remainingStorage: connectedCamera?.storageRemaining,
                                      batteryPercent: connectedCamera?.batteryPercent,
                                      isApEnabled: stateSubject.value.isApEnabled,
                                      isPreviewStreaming: isPreviewStreaming))
        discoveredCamerasSubject.send([])

        pendingScanResults = Self.mockCameras().filter { camera in
            var matches = true
            if let suffix = filter?.serialSuffix {
                matches = matches && camera.name.hasSuffix(suffix)
            }
            if let model = filter?.model {
                matches = matches && camera.model == model
            }
            return matches
        }
        discoveredCamerasSubject.send(pendingScanResults)

        return try await withCheckedThrowingContinuation { continuation in
            scanContinuation = continuation
        }
    }

    func stopScan() {
        guard let continuation = scanContinuation else { return }
        scanContinuation = nil
        let results = pendingScanResults
        pendingScanResults = []
        let nextState = stateBeforeScan ?? stateSubject.value
        stateBeforeScan = nil
        stateSubject.send(nextState)
        discoveredCamerasSubject.send(results)
        continuation.resume(returning: results)
    }

    func connect(to camera: DiscoveredCamera) async throws -> ConnectedCamera {
        stateSubject.send(CameraState(status: .connecting(to: camera),
                                      claimedControl: false,
                                      remainingStorage: nil,
                                      batteryPercent: nil,
                                      isApEnabled: false,
                                      isPreviewStreaming: false))
        try await Task.sleep(nanoseconds: 600_000_000)

        let connected = ConnectedCamera(camera: camera,
                                        firmwareVersion: "01.05.00",
                                        batteryPercent: 82,
                                        storageRemaining: Measurement(value: 76, unit: UnitInformationStorage.gigabytes))
        connectedCamera = connected
        claimedControl = false
        isPreviewStreaming = false
        let newState = CameraState(status: .connected(camera: connected),
                                   claimedControl: claimedControl,
                                   remainingStorage: connected.storageRemaining,
                                   batteryPercent: connected.batteryPercent,
                                   isApEnabled: false,
                                   isPreviewStreaming: false)
        stateSubject.send(newState)
        return connected
    }

    func claimControl() async throws {
        guard connectedCamera != nil else {
            throw GoProError.transportUnavailable
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        claimedControl = true
        var currentState = stateSubject.value
        currentState = CameraState(status: currentState.status,
                                   claimedControl: true,
                                   remainingStorage: currentState.remainingStorage,
                                   batteryPercent: currentState.batteryPercent,
                                   isApEnabled: currentState.isApEnabled,
                                   isPreviewStreaming: currentState.isPreviewStreaming)
        stateSubject.send(currentState)
    }

    func enableApAndConnect() async throws -> HttpSession {
        guard connectedCamera != nil else {
            throw GoProError.transportUnavailable
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        let session = HttpSession(baseURL: URL(string: "http://10.5.5.9:8080")!)
        var current = stateSubject.value
        current = CameraState(status: current.status,
                              claimedControl: claimedControl,
                              remainingStorage: current.remainingStorage,
                              batteryPercent: current.batteryPercent,
                              isApEnabled: true,
                              isPreviewStreaming: current.isPreviewStreaming)
        stateSubject.send(current)
        return session
    }

    func connectSta(ssid: String, password: String) async throws {
        guard connectedCamera != nil else {
            throw GoProError.transportUnavailable
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        if ssid.isEmpty || password.isEmpty {
            throw GoProError.userCancelled
        }
    }

    func startPreview() async throws {
        guard connectedCamera != nil else { throw GoProError.transportUnavailable }
        try await Task.sleep(nanoseconds: 250_000_000)
        guard claimedControl else { throw GoProError.controlNotClaimed }
        isPreviewStreaming = true
        updatePreviewState()
    }

    func stopPreview() async throws {
        guard connectedCamera != nil else { throw GoProError.transportUnavailable }
        try await Task.sleep(nanoseconds: 250_000_000)
        guard claimedControl else { throw GoProError.controlNotClaimed }
        isPreviewStreaming = false
        updatePreviewState()
    }

    func setMode(_ mode: CaptureMode) async throws {
        guard connectedCamera != nil else { throw GoProError.transportUnavailable }
        guard claimedControl else { throw GoProError.controlNotClaimed }
        if case .encoding = stateSubject.value.status {
            throw GoProError.cameraBusy
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        switch mode {
        case .video:
            settingsStore[.resolution] = settingsStore[.resolution] ?? .text("5.3K")
        case .photo:
            settingsStore[.resolution] = .text("27MP")
        case .timelapse:
            settingsStore[.resolution] = .text("4K")
        }
    }

    func shutter(start: Bool) async throws {
        guard connectedCamera != nil else { throw GoProError.transportUnavailable }
        guard claimedControl else { throw GoProError.controlNotClaimed }
        try await Task.sleep(nanoseconds: 200_000_000)
        let status: CameraConnectionStatus = start ? .encoding : .connected(camera: connectedCamera!)
        let state = CameraState(status: status,
                                claimedControl: claimedControl,
                                remainingStorage: connectedCamera?.storageRemaining,
                                batteryPercent: connectedCamera?.batteryPercent,
                                isApEnabled: stateSubject.value.isApEnabled,
                                isPreviewStreaming: isPreviewStreaming)
        stateSubject.send(state)
        if !start {
            appendLatestCapture()
        }
    }

    func loadPreset(id: Int) async throws {
        guard connectedCamera != nil else { throw GoProError.transportUnavailable }
        guard claimedControl else { throw GoProError.controlNotClaimed }
        try await Task.sleep(nanoseconds: 150_000_000)
        settingsStore[.resolution] = id % 2 == 0 ? .text("4K") : .text("5.3K")
    }

    func getSetting(_ id: SettingID) async throws -> SettingValue {
        guard let value = settingsStore[id] else { throw GoProError.featureUnsupported }
        try await Task.sleep(nanoseconds: 80_000_000)
        return value
    }

    func getSettingOption(_ id: SettingID) async throws -> SettingOption {
        let value = try await getSetting(id)
        let options = await availableOptions(for: id)
        if let match = options.first(where: { $0.value == value }) {
            return match
        }
        return SettingOption(value: value)
    }

    func setSetting(_ id: SettingID, option: SettingOption) async throws {
        guard connectedCamera != nil else { throw GoProError.transportUnavailable }
        guard claimedControl else { throw GoProError.controlNotClaimed }
        if case .encoding = stateSubject.value.status {
            throw GoProError.cameraBusy
        }
        settingsStore[id] = option.value
        try await Task.sleep(nanoseconds: 120_000_000)
    }

    func availableOptions(for id: SettingID) async -> [SettingOption] {
        switch id {
        case .resolution:
            let labels = ["1080p", "4K", "5.3K"]
            return labels.enumerated().map { index, label in
                SettingOption(value: .text(label), numericValue: index)
            }
        case .frameRate:
            let values = [24, 30, 60, 120]
            return values.enumerated().map { index, value in
                SettingOption(value: .int(value), numericValue: index)
            }
        case .lens:
            let labels = ["Wide", "Linear", "Narrow"]
            return labels.enumerated().map { index, label in
                SettingOption(value: .text(label), numericValue: index)
            }
        case .bitrate:
            let labels = ["Standard", "High"]
            return labels.enumerated().map { index, label in
                SettingOption(value: .text(label), numericValue: index)
            }
        case .hypersmooth:
            let flags = [true, false]
            return flags.enumerated().map { index, flag in
                SettingOption(value: .bool(flag), numericValue: index)
            }
        }
    }

    func fetchMediaList() async throws -> [MediaItem] {
        try await Task.sleep(nanoseconds: 150_000_000)
        return mediaItems.sorted { $0.capturedAt > $1.capturedAt }
    }

    func thumbnail(for item: MediaItem) async throws -> Data {
        guard mediaItems.contains(item) else { throw GoProError.mediaNotFound }
        try await Task.sleep(nanoseconds: 50_000_000)
        return Data("thumbnail-\(item.name)".utf8)
    }

    func download(_ item: MediaItem, progress: @escaping (Double) -> Void) async throws -> URL {
        guard mediaItems.contains(item) else { throw GoProError.mediaNotFound }
        try await Task.sleep(nanoseconds: 100_000_000)
        for step in stride(from: 0.1, through: 1.0, by: 0.2) {
            progress(step)
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(item.name).gpm")
        try "mock-data".data(using: .utf8)?.write(to: fileURL)
        return fileURL
    }

    func delete(_ item: MediaItem) async throws {
        guard let index = mediaItems.firstIndex(of: item) else { throw GoProError.mediaNotFound }
        try await Task.sleep(nanoseconds: 80_000_000)
        mediaItems.remove(at: index)
    }

    private func updatePreviewState() {
        let current = stateSubject.value
        let newState = CameraState(status: current.status,
                                   claimedControl: claimedControl,
                                   remainingStorage: current.remainingStorage,
                                   batteryPercent: current.batteryPercent,
                                   isApEnabled: current.isApEnabled,
                                   isPreviewStreaming: isPreviewStreaming)
        stateSubject.send(newState)
    }

    private func appendLatestCapture() {
        guard let camera = connectedCamera else { return }
        let filename = "GX\(Int.random(in: 1000...9999)).MP4"
        let newItem = MediaItem(name: filename,
                                type: .video,
                                size: Measurement(value: Double.random(in: 0.5...3.0), unit: .gigabytes),
                                duration: TimeInterval.random(in: 10...60),
                                capturedAt: Date(),
                                remotePath: "100GOPRO/\(filename)")
        mediaItems.insert(newItem, at: 0)
        let newState = CameraState(status: .connected(camera: camera),
                                   claimedControl: claimedControl,
                                   remainingStorage: camera.storageRemaining,
                                   batteryPercent: camera.batteryPercent,
                                   isApEnabled: stateSubject.value.isApEnabled,
                                   isPreviewStreaming: isPreviewStreaming)
        stateSubject.send(newState)
    }

    private static func generateMediaItems() -> [MediaItem] {
        (0..<5).map { index in
            let name = "GX010\(index).MP4"
            return MediaItem(name: name,
                             type: .video,
                             size: Measurement(value: Double.random(in: 0.8...2.4), unit: .gigabytes),
                             duration: TimeInterval.random(in: 15...90),
                             capturedAt: Calendar.current.date(byAdding: .day, value: -index, to: Date()) ?? Date(),
                             remotePath: "100GOPRO/\(name)")
        }
    }

    private static func mockCameras() -> [DiscoveredCamera] {
        [
            DiscoveredCamera(name: "GoPro HERO12-1A2B", model: .hero12, signalStrength: -45),
            DiscoveredCamera(name: "GoPro HERO11-8899", model: .hero11, signalStrength: -60),
            DiscoveredCamera(name: "GoPro MAX2-5577", model: .max2, signalStrength: -55)
        ]
    }
}
