import Foundation
import Combine
#if os(iOS)
import NetworkExtension
#endif

@MainActor
final class GoProSDKImpl: GoProSDK {
    static let shared = GoProSDKImpl()

    private let bleClient = GoProBLEClient()
    private let httpClient = GoProHTTPClient()
    private let stateSubject: CurrentValueSubject<CameraState, Never>
    private let discoveredCamerasSubject: CurrentValueSubject<[DiscoveredCamera], Never>
    private var connectedCamera: ConnectedCamera?
    private var keepAliveTask: Task<Void, Never>?
    private var optionsCache: [SettingID: [SettingOption]] = [:]
    private var wifiCredentials: GoProBLEClient.WiFiCredentials?
    private var httpSession: HttpSession?

    private init() {
        stateSubject = CurrentValueSubject(
            CameraState(status: .disconnected,
                        claimedControl: false,
                        remainingStorage: nil,
                        batteryPercent: nil,
                        isApEnabled: false,
                        isPreviewStreaming: false)
        )
        discoveredCamerasSubject = CurrentValueSubject([])
        bleClient.onDiscoveredDevices = { [weak self] cameras in
            self?.discoveredCamerasSubject.send(cameras)
        }
    }


    var statePublisher: AnyPublisher<CameraState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    var discoveredCamerasPublisher: AnyPublisher<[DiscoveredCamera], Never> {
        discoveredCamerasSubject.eraseToAnyPublisher()
    }

    // MARK: - Discovery & connection

    func scan(filter: ScanFilter?) async throws -> [DiscoveredCamera] {
        updateState { state in
            CameraState(status: .scanning,
                        claimedControl: state.claimedControl,
                        remainingStorage: state.remainingStorage,
                        batteryPercent: state.batteryPercent,
                        isApEnabled: state.isApEnabled,
                        isPreviewStreaming: state.isPreviewStreaming)
        }
        discoveredCamerasSubject.send([])
        let cameras = try await bleClient.scan(filter: filter)
        discoveredCamerasSubject.send(cameras)
        updateState { state in
            let status: CameraConnectionStatus
            if case .connected = state.status {
                status = state.status
            } else if case .encoding = state.status {
                status = state.status
            } else {
                status = .disconnected
            }
            return CameraState(status: status,
                               claimedControl: state.claimedControl,
                               remainingStorage: state.remainingStorage,
                               batteryPercent: state.batteryPercent,
                               isApEnabled: state.isApEnabled,
                               isPreviewStreaming: state.isPreviewStreaming)
        }
        return cameras
    }

    func stopScan() {
        bleClient.stopScan()
    }

    func connect(to camera: DiscoveredCamera) async throws -> ConnectedCamera {
        updateState { state in
            CameraState(status: .connecting(to: camera),
                        claimedControl: state.claimedControl,
                        remainingStorage: state.remainingStorage,
                        batteryPercent: state.batteryPercent,
                        isApEnabled: state.isApEnabled,
                        isPreviewStreaming: state.isPreviewStreaming)
        }
        optionsCache.removeAll()
        _ = try await bleClient.connect(to: camera)
        print("[GoProSDKImpl] BLE connect finished")
        bleClient.setConnectedCamera(id: camera.id)
        try await bleClient.claimControl()
        startKeepAliveLoop()

        let connected = ConnectedCamera(camera: camera,
                                        firmwareVersion: "Unknown",
                                        batteryPercent: 0,
                                        storageRemaining: Measurement(value: 0, unit: .gigabytes))
        connectedCamera = connected
        updateState { _ in
            CameraState(status: .connected(camera: connected),
                        claimedControl: true,
                        remainingStorage: connected.storageRemaining,
                        batteryPercent: connected.batteryPercent,
                        isApEnabled: false,
                        isPreviewStreaming: false)
        }
        return connected
    }

    func claimControl() async throws {
        try await bleClient.claimControl()
        try? await httpClient.claimControl()
        startKeepAliveLoop()
        updateState { current in
            CameraState(status: current.status,
                        claimedControl: true,
                        remainingStorage: current.remainingStorage,
                        batteryPercent: current.batteryPercent,
                        isApEnabled: current.isApEnabled,
                        isPreviewStreaming: current.isPreviewStreaming)
        }
    }

    func enableApAndConnect() async throws -> HttpSession {
        try await bleClient.toggleAccessPoint(enable: true)
        let credentials = try await bleClient.readWiFiCredentials()
        wifiCredentials = credentials

        #if os(iOS)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let configuration = NEHotspotConfiguration(ssid: credentials.ssid, passphrase: credentials.password, isWEP: false)
            configuration.joinOnce = true
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
        #else
        print("[GoProSDKImpl] Hotspot configuration not available on this platform")
        #endif

        let session = HttpSession(baseURL: URL(string: "http://10.5.5.9:8080")!)
        httpClient.updateBaseURL(session.baseURL)
        httpSession = session

        do {
            try await httpClient.claimControl()
        } catch {
            // Ignore claim errors during first handshake; BLE control already held.
        }

        await refreshCameraInfo()
        updateState { current in
            CameraState(status: current.status,
                        claimedControl: true,
                        remainingStorage: current.remainingStorage,
                        batteryPercent: current.batteryPercent,
                        isApEnabled: true,
                        isPreviewStreaming: current.isPreviewStreaming)
        }
        return session
    }

    func connectSta(ssid: String, password: String) async throws {
        do {
            try await bleClient.provisionSta(ssid: ssid, passphrase: password)
        } catch {
            throw GoProError.featureUnsupported
        }
    }

    // MARK: - Camera actions

    func startPreview() async throws {
        try await httpClient.startPreview()
        updateState { current in
            CameraState(status: current.status,
                        claimedControl: current.claimedControl,
                        remainingStorage: current.remainingStorage,
                        batteryPercent: current.batteryPercent,
                        isApEnabled: current.isApEnabled,
                        isPreviewStreaming: true)
        }
    }

    func stopPreview() async throws {
        try await httpClient.stopPreview()
        updateState { current in
            CameraState(status: current.status,
                        claimedControl: current.claimedControl,
                        remainingStorage: current.remainingStorage,
                        batteryPercent: current.batteryPercent,
                        isApEnabled: current.isApEnabled,
                        isPreviewStreaming: false)
        }
    }

    func setMode(_ mode: CaptureMode) async throws {
        switch mode {
        case .video:
            try? await bleClient.switchMode(.video)
        case .photo:
            try? await bleClient.switchMode(.photo)
        case .timelapse:
            try? await bleClient.switchMode(.timelapse)
        }
        try await httpClient.setMode(mode)
    }

    func shutter(start: Bool) async throws {
        try? await bleClient.startRecording(start)
        if start {
            try await httpClient.startRecording()
            updateState { state in
                CameraState(status: .encoding,
                            claimedControl: state.claimedControl,
                            remainingStorage: state.remainingStorage,
                            batteryPercent: state.batteryPercent,
                            isApEnabled: state.isApEnabled,
                            isPreviewStreaming: state.isPreviewStreaming)
            }
        } else {
            try await httpClient.stopRecording()
            await refreshCameraInfo()
        }
    }

    func loadPreset(id: Int) async throws {
        try await httpClient.loadPreset(id: id)
    }

    // MARK: - Settings

    func getSetting(_ id: SettingID) async throws -> SettingValue {
        let options = try await ensureOptions(for: id)
        let numeric = try await httpClient.fetchSettingValue(settingId: id.numericId)
        if let match = options.first(where: { $0.numericValue == numeric }) {
            return match.value
        }
        return .int(numeric)
    }

    func getSettingOption(_ id: SettingID) async throws -> SettingOption {
        let options = try await ensureOptions(for: id)
        let numeric = try await httpClient.fetchSettingValue(settingId: id.numericId)
        if let match = options.first(where: { $0.numericValue == numeric }) {
            return match
        }
        return SettingOption(value: .int(numeric), numericValue: numeric)
    }

    func setSetting(_ id: SettingID, option: SettingOption) async throws {
        guard let numeric = option.numericValue ?? (option.value.intValue) else {
            throw GoProHTTPError(kind: .cameraRejected("Unsupported option"), statusCode: nil, underlying: nil)
        }
        try await httpClient.setSetting(settingId: id.numericId, numericValue: numeric)
        optionsCache[id] = try await ensureOptions(for: id) // Refresh to reflect any dynamic labels
    }

    func availableOptions(for id: SettingID) async -> [SettingOption] {
        (try? await ensureOptions(for: id)) ?? []
    }

    // MARK: - Media

    func fetchMediaList() async throws -> [MediaItem] {
        try await httpClient.fetchMediaList()
    }

    func thumbnail(for item: MediaItem) async throws -> Data {
        try await httpClient.fetchThumbnail(for: item)
    }

    func download(_ item: MediaItem, progress: @escaping (Double) -> Void) async throws -> URL {
        try await httpClient.downloadMedia(item, progressHandler: progress)
    }

    func delete(_ item: MediaItem) async throws {
        try await httpClient.deleteMedia(item)
    }

    // MARK: - Internal helpers

    private func ensureOptions(for id: SettingID) async throws -> [SettingOption] {
        if let cached = optionsCache[id] {
            return cached
        }
        let options = try await httpClient.fetchSettingOptions(settingId: id.numericId)
        optionsCache[id] = options
        return options
    }

    private func refreshCameraInfo() async {
        guard let camera = connectedCamera else { return }
        do {
            let info = try await httpClient.fetchCameraInfo()
            let battery = info.battery ?? camera.batteryPercent
            let storage = info.freeStorageBytes.map { Measurement(value: Double($0), unit: UnitInformationStorage.bytes).converted(to: .gigabytes) } ?? camera.storageRemaining
            let firmware = info.firmware ?? camera.firmwareVersion
            let updated = ConnectedCamera(camera: camera.camera,
                                          firmwareVersion: firmware,
                                          batteryPercent: battery,
                                          storageRemaining: storage)
            connectedCamera = updated
            updateState { state in
                CameraState(status: state.status,
                            claimedControl: state.claimedControl,
                            remainingStorage: storage,
                            batteryPercent: battery,
                            isApEnabled: state.isApEnabled,
                            isPreviewStreaming: state.isPreviewStreaming)
            }
        } catch {
            // Ignore refresh errors
        }
    }

    private func startKeepAliveLoop() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self else { break }
                try? await self.bleClient.keepAlive()
                try? await self.httpClient.keepAlive()
            }
        }
    }

    private func updateState(_ transform: (CameraState) -> CameraState) {
        let current = stateSubject.value
        let newState = transform(current)
        stateSubject.send(newState)
    }
}

private extension SettingValue {
    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .bool(let flag): return flag ? 1 : 0
        case .text: return nil
        }
    }
}

private extension SettingID {
    /// Mapping to GoPro HTTP setting ids. These map to common HERO 9+ values.
    var numericId: Int {
        switch self {
        case .resolution: return 2
        case .frameRate: return 3
        case .lens: return 4
        case .bitrate: return 62
        case .hypersmooth: return 134
        }
    }
}
