import Foundation
import CoreBluetooth

final class GoProBLECentralManager: NSObject {
    @GoProBLEAtomic var onStateChange: ((CBManagerState) -> Void)?

    private var manager: CBCentralManager!
    private var peripherals: [UUID: GoProBLEPeripheral] = [:]

    var onPeripheralDiscovered: ((GoProBLEPeripheral, [String: Any], NSNumber) -> Void)?
    var onPeripheralConnected: ((GoProBLEPeripheral) -> Void)?
    var onPeripheralFailed: ((GoProBLEPeripheral, Error?) -> Void)?
    var onPeripheralDisconnected: ((GoProBLEPeripheral, Error?) -> Void)?

    private var targetServices: [CBUUID] = []

    override init() {
        super.init()
        manager = CBCentralManager(delegate: self, queue: DispatchQueue(label: "com.gopro.ble.central", qos: .default))
    }

    var isReady: Bool { manager.state == .poweredOn }

    func startScan(services: [CBUUID]) {
        guard isReady else {
            onStateChange = { [weak self] state in
                if state == .poweredOn {
                    self?.startScan(services: services)
                }
            }
            return
        }
        targetServices = services
        peripherals.removeAll()
        manager.scanForPeripherals(withServices: nil, options: nil)
//        manager.scanForPeripherals(withServices: [CBUUID(string: "FEA6")], options: nil)
    }

    func stopScan() {
        manager.stopScan()
    }

    func connect(peripheral: CBPeripheral) {
        manager.connect(peripheral, options: nil)
    }

    func disconnect(peripheral: CBPeripheral) {
        manager.cancelPeripheralConnection(peripheral)
    }

    func peripheral(for identifier: UUID) -> GoProBLEPeripheral? {
        peripherals[identifier]
    }

    func store(peripheral: GoProBLEPeripheral) {
        peripherals[peripheral.identifier] = peripheral
    }

    func peripheralDidInvalidate(_ cbPeripheral: CBPeripheral) {
        if let peripheral = peripherals[cbPeripheral.identifier] {
            onPeripheralDisconnected?(peripheral, GoProBLEError.networkError)
            peripherals.removeValue(forKey: cbPeripheral.identifier)
        }
    }
}

extension GoProBLECentralManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onStateChange?(central.state)
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String : Any],
                        rssi RSSI: NSNumber) {
        var isGoPro = false

        // 方式 1: 检查厂商 ID
        if let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            let bytes = [UInt8](manufacturerData)
            if bytes.count >= 2 {
                let companyId = UInt16(bytes[1]) << 8 | UInt16(bytes[0])
                if companyId == 0x02F2 {
                    isGoPro = true
                }
            }
        }
        
        // 方式 2: 检查 Service UUID
        if let serviceUUIDs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            if serviceUUIDs.contains(CBUUID(string: "FEA6")) {
                isGoPro = true
            }
        }
        
        if isGoPro {
            print("✅ 发现 GoPro: \(peripheral.identifier.uuidString)")
        }
        
        var name: String
        if let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name {
            name = advName
        } else if isGoPro {
            let shortId = peripheral.identifier.uuidString.suffix(4)
            name = "GoPro \(shortId)"
        } else {
            return
        }
        
        let wrapper = peripherals[peripheral.identifier] ?? GoProBLEPeripheral(peripheral: peripheral,
                                                                               localName: name,
                                                                               central: self)
        store(peripheral: wrapper)
        onPeripheralDiscovered?(wrapper, advertisementData, RSSI)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let wrapper = peripherals[peripheral.identifier] else { return }
        onPeripheralConnected?(wrapper)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard let wrapper = peripherals[peripheral.identifier] else { return }
        onPeripheralFailed?(wrapper, error)
        peripherals.removeValue(forKey: peripheral.identifier)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard let wrapper = peripherals[peripheral.identifier] else { return }
        onPeripheralDisconnected?(wrapper, error)
        peripherals.removeValue(forKey: peripheral.identifier)
    }
}
