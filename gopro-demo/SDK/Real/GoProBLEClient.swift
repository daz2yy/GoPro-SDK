import Foundation
import CoreBluetooth
import Combine

/// BLE client responsible for discovering GoPro cameras and executing the subset of
/// OpenGoPro commands required for the demo. It follows the BLE transport description
/// outlined in the OpenGoPro spec (TLV envelopes over the control characteristic).
@MainActor
final class GoProBLEClient: NSObject {
    enum BLEError: Error, LocalizedError {
        case bluetoothUnavailable
        case scanInProgress
        case connectionInProgress
        case cameraNotFound
        case characteristicMissing
        case timeout
        case responseMalformed
        case commandRejected(String)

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
            case .characteristicMissing:
                return "Camera characteristic missing"
            case .timeout:
                return "Camera timeout"
            case .responseMalformed:
                return "Malformed camera response"
            case .commandRejected(let message):
                return "Camera rejected command: \(message)"
            }
        }
    }

    struct WiFiCredentials {
        let ssid: String
        let password: String
    }

    private struct BLEDevice {
        let camera: DiscoveredCamera
        let peripheral: CBPeripheral
    }

    private struct PendingCommand {
        let token: UUID
        let commandId: UInt16
        let continuation: CheckedContinuation<Data, Error>
        let timeoutTask: Task<Void, Never>
    }

    private let serviceUUID = CBUUID(string: "B5F90000-0000-1000-8000-00805F9B34FB")
    private let notifyCharacteristicUUID = CBUUID(string: "B5F90001-0000-1000-8000-00805F9B34FB")
    private let commandCharacteristicUUID = CBUUID(string: "B5F90002-0000-1000-8000-00805F9B34FB")

    private var centralManager: CBCentralManager!
    private var discoveredDevices: [UUID: BLEDevice] = [:]
    private var activeScanFilter: ScanFilter?
    private var scanContinuation: CheckedContinuation<[DiscoveredCamera], Error>?
    private var connectContinuation: CheckedContinuation<CBPeripheral, Error>?
    private var serviceContinuation: CheckedContinuation<Void, Error>?
    private var pendingCommands: [PendingCommand] = []
    private var notifyCharacteristic: CBCharacteristic?
    private var commandCharacteristic: CBCharacteristic?
    private var connectedDevice: BLEDevice?
    private var notificationBuffer: Data = Data()

    private var stateContinuation: CheckedContinuation<Void, Error>?
    var onDiscoveredDevices: (([DiscoveredCamera]) -> Void)?

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - Discovery

    func scan(filter: ScanFilter?) async throws -> [DiscoveredCamera] {
        guard scanContinuation == nil else { throw BLEError.scanInProgress }
        try await ensureBluetoothIsReady()

        discoveredDevices.removeAll()
        activeScanFilter = filter
        onDiscoveredDevices?(filteredDevices(for: filter))

        return try await withCheckedThrowingContinuation { continuation in
            scanContinuation = continuation
            print("[GoProBLEClient] Starting BLE scan")
            centralManager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    func stopScan() {
        finishScanIfNeeded()
    }

    private func finishScanIfNeeded() {
        centralManager.stopScan()
        guard let continuation = scanContinuation else { return }
        let filter = activeScanFilter
        scanContinuation = nil
        activeScanFilter = nil
        let cameras = filteredDevices(for: filter)
        onDiscoveredDevices?(cameras)
        #if DEBUG
        print("[GoProBLEClient] Scan finished. Found \(cameras.count) GoPro candidates")
        #endif
        continuation.resume(returning: cameras)
    }

    private func filteredDevices(for filter: ScanFilter?) -> [DiscoveredCamera] {
        discoveredDevices.values.map { $0.camera }.filter { device in
            var matches = true
            if let suffix = filter?.serialSuffix {
                matches = matches && device.name.uppercased().hasSuffix(suffix.uppercased())
            }
            if let model = filter?.model {
                matches = matches && device.model == model
            }
            return matches
        }.sorted { $0.name < $1.name }
    }

    // MARK: - Connection

    func connect(to camera: DiscoveredCamera) async throws -> CBPeripheral {
        guard connectContinuation == nil else { throw BLEError.connectionInProgress }
        guard let device = discoveredDevices[camera.id] else {
            throw BLEError.cameraNotFound
        }
        try await ensureBluetoothIsReady()

        let peripheral: CBPeripheral = try await withCheckedThrowingContinuation { continuation in
            connectContinuation = continuation
            connectedDevice = device
            centralManager.connect(device.peripheral, options: nil)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            serviceContinuation = continuation
            peripheral.discoverServices([serviceUUID])
        }

        return peripheral
    }

    func disconnect() {
        if let device = connectedDevice {
            centralManager.cancelPeripheralConnection(device.peripheral)
        }
        connectedDevice = nil
        notifyCharacteristic = nil
        commandCharacteristic = nil
        pendingCommands.removeAll()
    }

    // MARK: - BLE Commands

    func readWiFiCredentials() async throws -> WiFiCredentials {
        let commandId: UInt16 = 0x108 // Wifi credentials query (per OpenGoPro BLE spec v2.1)
        let response = try await sendCommand(commandId: commandId, payload: Data())
        guard response.count >= 4 else { throw BLEError.responseMalformed }
        // TLV decode
        var reader = DataReader(data: response)
        var ssid = ""
        var password = ""
        while let element = reader.nextTLV() {
            switch element.type {
            case 0x01:
                ssid = String(data: element.value, encoding: .utf8) ?? ""
            case 0x02:
                password = String(data: element.value, encoding: .utf8) ?? ""
            default:
                break
            }
        }
        guard !ssid.isEmpty else { throw BLEError.responseMalformed }
        return WiFiCredentials(ssid: ssid, password: password)
    }

    func toggleAccessPoint(enable: Bool) async throws {
        let commandId: UInt16 = 0x109 // wifi AP control
        var payload = Data()
        payload.append(TLV(type: 0x01, value: Data([enable ? 0x01 : 0x00])).encode())
        _ = try await sendCommand(commandId: commandId, payload: payload)
    }

    func provisionSta(ssid: String, passphrase: String) async throws {
        let commandId: UInt16 = 0x10A // wifi provision
        var payload = Data()
        payload.append(TLV(type: 0x01, value: Data(ssid.utf8)).encode())
        payload.append(TLV(type: 0x02, value: Data(passphrase.utf8)).encode())
        _ = try await sendCommand(commandId: commandId, payload: payload)
    }

    func claimControl() async throws {
        let commandId: UInt16 = 0x3
        _ = try await sendCommand(commandId: commandId, payload: Data())
    }

    func keepAlive() async throws {
        let commandId: UInt16 = 0x5
        _ = try await sendCommand(commandId: commandId, payload: Data())
    }

    func releaseControl() {
        Task {
            let commandId: UInt16 = 0x4
            _ = try? await sendCommand(commandId: commandId, payload: Data())
        }
    }

    // MARK: - Command transport

    private func sendCommand(commandId: UInt16, payload: Data) async throws -> Data {
        guard let characteristic = commandCharacteristic else { throw BLEError.characteristicMissing }
        return try await withCheckedThrowingContinuation { continuation in
            let token = UUID()
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await MainActor.run {
                    guard let self,
                          let index = self.pendingCommands.firstIndex(where: { $0.token == token }) else { return }
                    let pending = self.pendingCommands.remove(at: index)
                    pending.continuation.resume(throwing: BLEError.timeout)
                }
            }

            let pending = PendingCommand(token: token, commandId: commandId, continuation: continuation, timeoutTask: timeoutTask)
            pendingCommands.append(pending)

            let frame = buildFrame(commandId: commandId, payload: payload)
            connectedDevice?.peripheral.writeValue(frame, for: characteristic, type: .withResponse)
        }
    }

    private func buildFrame(commandId: UInt16, payload: Data) -> Data {
        var body = Data()
        body.append(TLV(type: 0x01, value: Data(commandId.bigEndianBytes)).encode())
        if !payload.isEmpty {
            body.append(payload)
        }

        var frame = Data()
        frame.append(contentsOf: [0x01, 0x01])
        frame.append(UInt8(body.count & 0xFF))
        frame.append(UInt8((body.count >> 8) & 0xFF))
        frame.append(body)
        return frame
    }

    // MARK: - Helpers

    private func ensureBluetoothIsReady() async throws {
        if centralManager.state != .poweredOn {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stateContinuation = continuation
            }
        }
        guard centralManager.state == .poweredOn else { throw BLEError.bluetoothUnavailable }
    }
}

// MARK: - CBCentralManagerDelegate

extension GoProBLEClient: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            #if DEBUG
            print("[GoProBLEClient] Central state updated: \(central.state.rawValue)")
            #endif
            if central.state == .poweredOn {
                self.stateContinuation?.resume()
                self.stateContinuation = nil
            } else if central.state == .unsupported || central.state == .unauthorized || central.state == .poweredOff {
                self.stateContinuation?.resume(throwing: BLEError.bluetoothUnavailable)
                self.stateContinuation = nil
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let name = peripheral.name ?? "Unknown"
            let uppercased = name.uppercased()
            let identifier = peripheral.identifier.uuidString

            let advertisedServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
            let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            let matchesManufacturer = manufacturerData?.starts(with: [0x47, 0x4f]) ?? false // "GO"

            let matchesService = advertisedServices.contains(self.serviceUUID)
            let matchesName = uppercased.contains("GOPRO") || uppercased.hasPrefix("HERO") || uppercased.hasPrefix("GO ")

            guard matchesManufacturer || matchesService || matchesName else { return }

            #if DEBUG
            print("[GoProBLEClient] Discovered GoPro candidate: \(identifier) name=\(name) RSSI=\(RSSI.intValue) adv=\(advertisementData)")
            #else
            print("Discovered GoPro candidate: \(name) RSSI=\(RSSI.intValue)")
            #endif

            let cameraModel = CameraModel(rawValue: name) ?? inferModel(from: name)
            let camera = DiscoveredCamera(id: peripheral.identifier,
                                          name: name,
                                          model: cameraModel,
                                          signalStrength: RSSI.intValue)
            self.discoveredDevices[peripheral.identifier] = BLEDevice(camera: camera, peripheral: peripheral)
            self.onDiscoveredDevices?(self.filteredDevices(for: self.activeScanFilter))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            peripheral.delegate = self
            self.connectContinuation?.resume(returning: peripheral)
            self.connectContinuation = nil
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.connectContinuation?.resume(throwing: error ?? BLEError.connectionInProgress)
            self.connectContinuation = nil
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingCommands.forEach { pending in pending.timeoutTask.cancel(); pending.continuation.resume(throwing: BLEError.connectionInProgress) }
            self.pendingCommands.removeAll()
            self.notifyCharacteristic = nil
            self.commandCharacteristic = nil
        }
    }
}

// MARK: - CBPeripheralDelegate

extension GoProBLEClient: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.serviceContinuation?.resume(throwing: error)
                self.serviceContinuation = nil
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == self.serviceUUID }) else {
                self.serviceContinuation?.resume(throwing: BLEError.characteristicMissing)
                self.serviceContinuation = nil
                return
            }
            peripheral.discoverCharacteristics([self.notifyCharacteristicUUID, self.commandCharacteristicUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.serviceContinuation?.resume(throwing: error)
                self.serviceContinuation = nil
                return
            }
            self.notifyCharacteristic = service.characteristics?.first(where: { $0.uuid == self.notifyCharacteristicUUID })
            self.commandCharacteristic = service.characteristics?.first(where: { $0.uuid == self.commandCharacteristicUUID })
            guard let notifyCharacteristic = self.notifyCharacteristic, self.commandCharacteristic != nil else {
                self.serviceContinuation?.resume(throwing: BLEError.characteristicMissing)
                self.serviceContinuation = nil
                return
            }
            peripheral.setNotifyValue(true, for: notifyCharacteristic)
            self.serviceContinuation?.resume()
            self.serviceContinuation = nil
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.handleResponse(data: nil, error: error)
                return
            }
            guard let data = characteristic.value else { return }
            self.notificationBuffer.append(data)
            self.handleResponse(data: self.notificationBuffer, error: nil)
            self.notificationBuffer.removeAll(keepingCapacity: true)
        }
    }

    private func handleResponse(data: Data?, error: Error?) {
        guard let pending = pendingCommands.first else { return }
        pending.timeoutTask.cancel()
        pendingCommands.removeFirst()

        if let error {
            pending.continuation.resume(throwing: error)
            return
        }
        guard let data else {
            pending.continuation.resume(throwing: BLEError.responseMalformed)
            return
        }
        pending.continuation.resume(returning: data)
    }
}

// MARK: - Helpers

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

private struct TLV {
    let type: UInt16
    let value: Data

    func encode() -> Data {
        var data = Data()
        data.append(type.bigEndianBytes)
        data.append(UInt16(value.count).bigEndianBytes)
        data.append(value)
        return data
    }
}

private struct DataReader {
    struct TLVElement {
        let type: UInt16
        let length: UInt16
        let value: Data
    }

    private var offset: Int = 0
    private let data: Data

    init(data: Data) {
        self.data = data
    }

    mutating func nextTLV() -> TLVElement? {
        guard offset + 4 <= data.count else { return nil }
        let type = data.readUInt16(at: offset)
        let length = data.readUInt16(at: offset + 2)
        guard offset + 4 + Int(length) <= data.count else { return nil }
        let value = data.subdata(in: offset + 4 ..< offset + 4 + Int(length))
        offset += 4 + Int(length)
        return TLVElement(type: type, length: length, value: value)
    }
}

private extension UInt16 {
    var bigEndianBytes: Data {
        var value = self.bigEndian
        return Data(bytes: &value, count: MemoryLayout<UInt16>.size)
    }
}

private extension Data {
    func readUInt16(at index: Int) -> UInt16 {
        guard index + 1 < count else { return 0 }
        let high = UInt16(self[index]) << 8
        let low = UInt16(self[index + 1])
        return high | low
    }
}
