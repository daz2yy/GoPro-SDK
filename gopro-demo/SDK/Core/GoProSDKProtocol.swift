import Foundation
import Combine

public struct HttpSession: Equatable {
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }
}

@MainActor
public protocol GoProSDK {
    var statePublisher: AnyPublisher<CameraState, Never> { get }
    var discoveredCamerasPublisher: AnyPublisher<[DiscoveredCamera], Never> { get }

    func scan(filter: ScanFilter?) async throws -> [DiscoveredCamera]
    func stopScan()
    func connect(to camera: DiscoveredCamera) async throws -> ConnectedCamera
    func claimControl() async throws
    func enableApAndConnect() async throws -> HttpSession
    func connectSta(ssid: String, password: String) async throws

    func startPreview() async throws
    func stopPreview() async throws
    func setMode(_ mode: CaptureMode) async throws
    func shutter(start: Bool) async throws
    func loadPreset(id: Int) async throws

    func getSetting(_ id: SettingID) async throws -> SettingValue
    func getSettingOption(_ id: SettingID) async throws -> SettingOption
    func setSetting(_ id: SettingID, option: SettingOption) async throws
    func availableOptions(for id: SettingID) async -> [SettingOption]

    func fetchMediaList() async throws -> [MediaItem]
    func thumbnail(for item: MediaItem) async throws -> Data
    func download(_ item: MediaItem, progress: @escaping (Double) -> Void) async throws -> URL
    func delete(_ item: MediaItem) async throws
}

public extension GoProSDK {
    func getSettingOption(_ id: SettingID) async throws -> SettingOption {
        let value = try await getSetting(id)
        let options = await availableOptions(for: id)
        return options.first(where: { $0.value == value }) ?? SettingOption(value: value)
    }
}
