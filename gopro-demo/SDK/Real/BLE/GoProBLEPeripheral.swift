import Foundation
import CoreBluetooth

final class GoProBLEPeripheral: NSObject {
    let identifier: UUID
    let name: String

    private let queue = DispatchQueue(label: "com.gopro.ble.peripheral", qos: .default)
    private weak var central: GoProBLECentralManager?

    private(set) var cbPeripheral: CBPeripheral
    var onConnect: ((Error?) -> Void)?
    var onDisconnect: ((Error?) -> Void)?

    private var discoveredServiceCallbacks: [((Error?) -> Void)] = []
    private var discoveredCharacteristicCallbacks: [((Error?) -> Void)] = []
    private var readCallbacks: [((Result<Data, Error>) -> Void)] = []
    private var writeCallbacks: [((Error?) -> Void)] = []
    private var notificationCallbacks: [((Error?) -> Void)] = []
    private var observers: [CBUUID: (Data) -> Void] = [:]

    init(peripheral: CBPeripheral, localName: String, central: GoProBLECentralManager) {
        self.identifier = peripheral.identifier
        self.name = localName
        self.cbPeripheral = peripheral
        self.central = central
        super.init()
        cbPeripheral.delegate = self
    }

    func connect(completion: ((Error?) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            if let completion {
                self.onConnect = { error in
                    DispatchQueue.main.async {
                        completion(error)
                    }
                }
            }
            self.central?.connect(peripheral: self.cbPeripheral)
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.central?.disconnect(peripheral: self.cbPeripheral)
            self.onConnect = nil
            self.onDisconnect = nil
            self.discoveredServiceCallbacks = []
            self.discoveredCharacteristicCallbacks = []
            self.readCallbacks = []
            self.writeCallbacks = []
            self.notificationCallbacks = []
            self.observers.removeAll()
        }
    }

    func sendCommand(_ data: Data,
                     serviceUUID: CBUUID,
                     requestUUID: CBUUID,
                     responseUUID: CBUUID,
                     responseManager: GoProBLEResponseManager,
                     completion: @escaping (Result<GoProBLEResponse, Error>) -> Void) {
        registerObserver(serviceUUID: serviceUUID, characteristicUUID: responseUUID) { [weak responseManager] payload in
            guard let manager = responseManager else { return }
            do {
                if let response = try manager.processIncomingData(payload) {
                    completion(.success(response))
                }
            } catch {
                completion(.failure(error))
            }
        } completion: { [weak self] error in
            if let error {
                completion(.failure(error))
                return
            }
            self?.write(data: data, serviceUUID: serviceUUID, characteristicUUID: requestUUID) { error in
                if let error {
                    completion(.failure(error))
                }
            }
        }
    }

    func write(data: Data,
               serviceUUID: CBUUID,
               characteristicUUID: CBUUID,
               completion: ((Error?) -> Void)?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoverCharacteristic(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) { result in
                switch result {
                case .success(let characteristic):
                    if let completion {
                        self.writeCallbacks.append(completion)
                        self.cbPeripheral.writeValue(data, for: characteristic, type: .withResponse)
                    } else {
                        self.cbPeripheral.writeValue(data, for: characteristic, type: .withoutResponse)
                    }
                case .failure(let error):
                    completion?(error)
                }
            }
        }
    }

    func readValue(serviceUUID: CBUUID,
                   characteristicUUID: CBUUID,
                   completion: @escaping (Result<Data, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoverCharacteristic(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) { result in
                switch result {
                case .success(let characteristic):
                    self.readCallbacks.append(completion)
                    self.cbPeripheral.readValue(for: characteristic)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    func registerObserver(serviceUUID: CBUUID,
                          characteristicUUID: CBUUID,
                          observer: @escaping (Data) -> Void,
                          completion: ((Error?) -> Void)?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoverCharacteristic(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID) { result in
                switch result {
                case .success(let characteristic):
                    if characteristic.isNotifying {
                        self.observers[characteristicUUID] = observer
                        completion?(nil)
                        return
                    }
                    if let completion {
                        self.notificationCallbacks.append(completion)
                    }
                    self.observers[characteristicUUID] = observer
                    self.cbPeripheral.setNotifyValue(true, for: characteristic)
                case .failure(let error):
                    completion?(error)
                }
            }
        }
    }

    private func discoverService(_ uuid: CBUUID, completion: @escaping (Result<CBService, Error>) -> Void) {
        if let service = cbPeripheral.services?.first(where: { $0.uuid == uuid }) {
            completion(.success(service))
            return
        }
        discoveredServiceCallbacks.append { [weak self] error in
            guard let self else { return }
            if let service = self.cbPeripheral.services?.first(where: { $0.uuid == uuid }) {
                completion(.success(service))
            } else {
                completion(.failure(error ?? GoProBLEError.invalidRequest))
            }
        }
        cbPeripheral.discoverServices([uuid])
    }

    private func discoverCharacteristic(serviceUUID: CBUUID,
                                         characteristicUUID: CBUUID,
                                         completion: @escaping (Result<CBCharacteristic, Error>) -> Void) {
        discoverService(serviceUUID) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let service):
                if let characteristic = service.characteristics?.first(where: { $0.uuid == characteristicUUID }) {
                    completion(.success(characteristic))
                    return
                }
                self.discoveredCharacteristicCallbacks.append { [weak self] error in
                    guard let self else { return }
                    if let characteristic = service.characteristics?.first(where: { $0.uuid == characteristicUUID }) {
                        completion(.success(characteristic))
                    } else {
                        completion(.failure(error ?? GoProBLEError.invalidRequest))
                    }
                }
                self.cbPeripheral.discoverCharacteristics([characteristicUUID], for: service)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }
}

extension GoProBLEPeripheral: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoveredServiceCallbacks.first?(error)
            if !self.discoveredServiceCallbacks.isEmpty {
                self.discoveredServiceCallbacks.removeFirst()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoveredCharacteristicCallbacks.first?(error)
            if !self.discoveredCharacteristicCallbacks.isEmpty {
                self.discoveredCharacteristicCallbacks.removeFirst()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.writeCallbacks.first?(error)
            if !self.writeCallbacks.isEmpty {
                self.writeCallbacks.removeFirst()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.notificationCallbacks.first?(error)
            if !self.notificationCallbacks.isEmpty {
                self.notificationCallbacks.removeFirst()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let data = characteristic.value
        let isNotifying = characteristic.isNotifying
        let uuid = characteristic.uuid

        queue.async { [weak self] in
            guard let self else { return }
            if isNotifying {
                if let payload = data, let observer = self.observers[uuid] {
                    observer(payload)
                }
            } else {
                if let error {
                    self.readCallbacks.first?(.failure(error))
                } else if let payload = data {
                    self.readCallbacks.first?(.success(payload))
                }
                if !self.readCallbacks.isEmpty {
                    self.readCallbacks.removeFirst()
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.onDisconnect?(GoProBLEError.networkError)
            self.central?.peripheralDidInvalidate(peripheral)
        }
    }
}
