import Foundation
import CoreBluetooth

@MainActor
final class GoProBLEClient {
    enum BLEError: Error, LocalizedError {
        case bluetoothUnavailable
        case scanInProgress
        case connectionInProgress
        case cameraNotFound
        case timeout
        case commandRejected(String)
        case missingPeripheral

        var errorDescription: String? {
            switch self {
            case .bluetoothUnavailable:
                return "Bluetooth unavailable"
            case .scanInProgress:
                return "Scan already in progress"
            case .connectionInProgress:
                return "Another connection is in progress"
            case .cameraNotFound:
                return "Camera not found"
            case .timeout:
                return "Camera timeout"
            case .commandRejected(let message):
                return "Camera rejected command: \(message)"
            case .missingPeripheral:
                return "No connected camera"
            }
        }
    }

    struct WiFiCredentials {
        let ssid: String
        let password: String
    }

    private let centralManager = GoProBLECentralManager()
    private var discoveredPeripherals: [UUID: GoProBLEPeripheral] = [:]
    private var discoveredCameras: [UUID: DiscoveredCamera] = [:]

    private var scanContinuation: CheckedContinuation<[DiscoveredCamera], Error>?
    private var connectContinuation: CheckedContinuation<GoProBLEPeripheral, Error>?
    private var stateContinuation: CheckedContinuation<Void, Error>?
    private var filter: ScanFilter?

    private var connectedPeripheral: GoProBLEPeripheral?

    var onDiscoveredDevices: (([DiscoveredCamera]) -> Void)?

    init() {
        centralManager.onPeripheralDiscovered = { [weak self] peripheral, advertisement, rssi in
            guard let self else { return }
            Task { @MainActor in
                self.handleDiscovery(peripheral: peripheral, advertisement: advertisement, rssi: rssi)
            }
        }
        centralManager.onPeripheralConnected = { [weak self] peripheral in
            guard let self else { return }
            Task { @MainActor in
                print("[GoProBLEClient] Connected peripheral \(peripheral.identifier)")
                self.connectContinuation?.resume(returning: peripheral)
                self.connectContinuation = nil
            }
        }
        centralManager.onPeripheralFailed = { [weak self] peripheral, error in
            guard let self else { return }
            Task { @MainActor in
                print("[GoProBLEClient] Failed to connect peripheral \(peripheral.identifier) error=\(String(describing: error))")
                self.connectContinuation?.resume(throwing: error ?? BLEError.connectionInProgress)
                self.connectContinuation = nil
                self.discoveredPeripherals.removeValue(forKey: peripheral.identifier)
                self.discoveredCameras.removeValue(forKey: peripheral.identifier)
                self.publishDiscovered()
            }
        }
        centralManager.onPeripheralDisconnected = { [weak self] peripheral, error in
            guard let self else { return }
            Task { @MainActor in
                if self.connectedPeripheral?.identifier == peripheral.identifier {
                    self.connectedPeripheral = nil
                }
                self.discoveredPeripherals.removeValue(forKey: peripheral.identifier)
                self.discoveredCameras.removeValue(forKey: peripheral.identifier)
                self.publishDiscovered()
            }
        }
        centralManager.onStateChange = { [weak self] state in
            guard let self else { return }
            Task { @MainActor in
                if state == .poweredOn {
                    self.stateContinuation?.resume()
                } else if state == .unsupported || state == .unauthorized || state == .poweredOff {
                    self.stateContinuation?.resume(throwing: BLEError.bluetoothUnavailable)
                }
                self.stateContinuation = nil
            }
        }
    }

    // MARK: - Scanning

    func scan(filter: ScanFilter?) async throws -> [DiscoveredCamera] {
        guard scanContinuation == nil else { throw BLEError.scanInProgress }
        try await ensureBluetoothReady()

        discoveredPeripherals.removeAll()
        discoveredCameras.removeAll()
        self.filter = filter
        publishDiscovered()

        centralManager.startScan(services: [GoProBLEUUIDs.mainService])

        return try await withCheckedThrowingContinuation { continuation in
            scanContinuation = continuation
        }
    }

    func stopScan() {
        centralManager.stopScan()
        finishScanIfNeeded()
    }

    private func finishScanIfNeeded() {
        guard let continuation = scanContinuation else { return }
        scanContinuation = nil
        continuation.resume(returning: filteredCameras())
    }

    private func handleDiscovery(peripheral: GoProBLEPeripheral,
                                 advertisement: [String: Any],
                                 rssi: NSNumber) {
        let localName = advertisement[CBAdvertisementDataLocalNameKey] as? String
        let resolvedName = localName ?? peripheral.name ?? "GoPro-\(peripheral.identifier.uuidString.prefix(4))"
        let upper = resolvedName.uppercased()

        let advertisedServices = (advertisement[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let overflowServices = (advertisement[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID]) ?? []
        let solicitedServices = (advertisement[CBAdvertisementDataSolicitedServiceUUIDsKey] as? [CBUUID]) ?? []
        let manufacturerData = advertisement[CBAdvertisementDataManufacturerDataKey] as? Data

        let matchesService = advertisedServices.contains(GoProBLEUUIDs.mainService)
            || overflowServices.contains(GoProBLEUUIDs.mainService)
            || solicitedServices.contains(GoProBLEUUIDs.mainService)
        let matchesName = upper.contains("GOPRO") || upper.hasPrefix("HERO") || upper.hasPrefix("GO")
        let matchesManufacturer = manufacturerData?.starts(with: [0x47, 0x4F]) ?? false // "GO"

        guard matchesService || matchesName || matchesManufacturer else { return }

        let cameraModel = CameraModel(rawValue: resolvedName) ?? inferModel(from: resolvedName)
        let camera = DiscoveredCamera(id: peripheral.identifier,
                                      name: resolvedName,
                                      model: cameraModel,
                                      signalStrength: rssi.intValue)
        discoveredPeripherals[peripheral.identifier] = peripheral
        discoveredCameras[peripheral.identifier] = camera
        print("[GoProBLEClient] Discovered camera \(resolvedName) id=\(peripheral.identifier)")
        publishDiscovered()
    }

    private func publishDiscovered() {
        let cameras = filteredCameras()
        onDiscoveredDevices?(cameras)
    }

    private func filteredCameras() -> [DiscoveredCamera] {
        discoveredCameras.values.filter { camera in
            var matches = true
            if let suffix = filter?.serialSuffix {
                matches = matches && camera.name.uppercased().hasSuffix(suffix.uppercased())
            }
            if let model = filter?.model {
                matches = matches && camera.model == model
            }
            return matches
        }.sorted { $0.name < $1.name }
    }

    // MARK: - Connection

    func connect(to camera: DiscoveredCamera) async throws -> CBPeripheral {
        guard connectContinuation == nil else { throw BLEError.connectionInProgress }
        guard let peripheral = discoveredPeripherals[camera.id] else { throw BLEError.cameraNotFound }
        try await ensureBluetoothReady()
        centralManager.stopScan()
        print("[GoProBLEClient] Connecting to \(camera.name) id=\(camera.id)")
        return try await withCheckedThrowingContinuation { continuation in
            connectContinuation = continuation
            peripheral.connect { [weak self] error in
                guard let self else { return }
                if let error {
                    self.connectContinuation?.resume(throwing: error)
                    self.connectContinuation = nil
                }
            }
        }.cbPeripheral
    }

    func setConnectedCamera(id: UUID) {
        print("[GoProBLEClient] setConnectedCamera id=\(id)")
        connectedPeripheral = discoveredPeripherals[id]
    }

    func disconnect() {
        connectedPeripheral?.disconnect()
        connectedPeripheral = nil
    }

    // MARK: - Operations

    func readWiFiCredentials() async throws -> WiFiCredentials {
        let ssidData = try await readCharacteristic(service: GoProBLEUUIDs.wifiApService,
                                                    characteristic: GoProBLEUUIDs.wifiSSID)
        let passwordData = try await readCharacteristic(service: GoProBLEUUIDs.wifiApService,
                                                        characteristic: GoProBLEUUIDs.wifiPassword)
        guard let ssid = String(data: ssidData, encoding: .utf8), !ssid.isEmpty else {
            throw BLEError.commandRejected("Empty SSID")
        }
        let password = String(data: passwordData, encoding: .utf8) ?? ""
        return WiFiCredentials(ssid: ssid, password: password)
    }

    func toggleAccessPoint(enable: Bool) async throws {
        let data = enable ? GoProBLEUUIDs.wifiEnable : GoProBLEUUIDs.wifiDisable
        let response = try await sendCommand(data, request: GoProBLEUUIDs.commandRequest, response: GoProBLEUUIDs.commandResponse)
        guard response.isSuccess else {
            throw BLEError.commandRejected("status=\(response.statusCode ?? 0)")
        }
    }

    func provisionSta(ssid: String, passphrase: String) async throws {
        // TODO: Implement provisioning if needed. For now surface unsupported error to align with reference behaviour.
        throw BLEError.commandRejected("Station provisioning not supported")
    }

    func claimControl() async throws {
        // Reference implementation keeps control implicitly; no explicit command required.
    }

    func keepAlive() async throws {
        // No-op for reference alignment.
    }

    func releaseControl() {
        // No-op for reference alignment.
    }

    func startRecording(_ start: Bool) async throws {
        let data = start ? GoProBLEUUIDs.shutterOn : GoProBLEUUIDs.shutterOff
        let response = try await sendCommand(data,
                                             request: GoProBLEUUIDs.commandRequest,
                                             response: GoProBLEUUIDs.commandResponse)
        guard response.isSuccess else {
            throw BLEError.commandRejected("status=\(response.statusCode ?? 0)")
        }
    }

    func switchMode(_ mode: GoProBLEMode) async throws {
        let response = try await sendCommand(mode.commandData,
                                             request: GoProBLEUUIDs.commandRequest,
                                             response: GoProBLEUUIDs.commandResponse)
        guard response.isSuccess else {
            throw BLEError.commandRejected("status=\(response.statusCode ?? 0)")
        }
    }

    func switchResolution(_ resolution: GoProBLEResolution) async throws {
        let response = try await sendCommand(resolution.commandData,
                                             request: GoProBLEUUIDs.settingsRequest,
                                             response: GoProBLEUUIDs.settingsResponse)
        guard response.isSuccess else {
            throw BLEError.commandRejected("status=\(response.statusCode ?? 0)")
        }
    }

    func switchFps(_ fps: GoProBLEFps) async throws {
        let response = try await sendCommand(fps.commandData,
                                             request: GoProBLEUUIDs.settingsRequest,
                                             response: GoProBLEUUIDs.settingsResponse)
        guard response.isSuccess else {
            throw BLEError.commandRejected("status=\(response.statusCode ?? 0)")
        }
    }

    // MARK: - Helpers

    private func ensureBluetoothReady() async throws {
        if centralManager.isReady { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateContinuation = continuation
        }
    }

    private func readCharacteristic(service: CBUUID, characteristic: CBUUID) async throws -> Data {
        guard let peripheral = connectedPeripheral else { throw BLEError.missingPeripheral }
        return try await withCheckedThrowingContinuation { continuation in
            peripheral.readValue(serviceUUID: service, characteristicUUID: characteristic) { result in
                switch result {
                case .success(let data):
                    continuation.resume(returning: data)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func sendCommand(_ data: Data,
                             request: CBUUID,
                             response: CBUUID) async throws -> GoProBLEResponse {
        guard let peripheral = connectedPeripheral else { throw BLEError.missingPeripheral }
        let responseManager = GoProBLEResponseManager()
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let timeout = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !resumed else { return }
                resumed = true
                continuation.resume(throwing: BLEError.timeout)
            }

            peripheral.sendCommand(data,
                                   serviceUUID: GoProBLEUUIDs.mainService,
                                   requestUUID: request,
                                   responseUUID: response,
                                   responseManager: responseManager) { result in
                Task { @MainActor in
                    guard !resumed else { return }
                    resumed = true
                    timeout.cancel()
                    switch result {
                    case .success(let response):
                        continuation.resume(returning: response)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}

private func inferModel(from name: String?) -> CameraModel {
    guard let name else { return .hero11 }
    if name.contains("HERO9") { return .hero9 }
    if name.contains("HERO10") { return .hero10 }
    if name.contains("HERO11 Mini") { return .hero11Mini }
    if name.contains("HERO11") { return .hero11 }
    if name.contains("HERO12") { return .hero12 }
    if name.contains("HERO13") { return .hero13 }
    if name.contains("MAX") { return .max2 }
    return .hero11
}
