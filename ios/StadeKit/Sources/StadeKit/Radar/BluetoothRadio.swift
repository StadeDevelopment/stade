@preconcurrency import CoreBluetooth
import Foundation

@MainActor
final class BluetoothRadio: NSObject, RadarRadio {
    weak var delegate: (any RadarRadioDelegate)?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheralManager?
    private var sighted = [UUID: CBPeripheral]()
    private var connections = [UUID: BluetoothConnection]()
    private var broadcasts = false
    private var hasService = false

    private static let service = CBUUID(string: RadarProtocol.service)
    private static let rememberedDevices = 256

    var status: RadarStatus {
        switch CBManager.authorization {
        case .notDetermined: return .permissionRequired(denied: false)
        case .denied, .restricted: return .permissionRequired(denied: true)
        default: break
        }
        return switch central?.state {
        case .poweredOn: .scanning
        case .poweredOff: .bluetoothOff
        case .unsupported: .unsupported
        case .unauthorized: .permissionRequired(denied: true)
        default: .starting
        }
    }

    func turnOn(asking: Bool) {
        guard asking || CBManager.authorization == .allowedAlways else { return }
        if asking, central?.state == .poweredOff { central = nil }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: asking])
        }
        if peripheral == nil {
            peripheral = CBPeripheralManager(delegate: self, queue: .main, options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
        }
    }

    func startScanning() {
        guard let central, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func stopScanning() {
        guard let central, central.state == .poweredOn else { return }
        central.stopScan()
    }

    func startBroadcasting() {
        broadcasts = true
        broadcast()
    }

    func stopBroadcasting() {
        broadcasts = false
        hasService = false
        if let peripheral, peripheral.state == .poweredOn {
            peripheral.stopAdvertising()
            peripheral.removeAllServices()
        }
        delegate?.radioIsBroadcasting(false)
    }

    func connect(to id: UUID) async throws -> any RadarConnection {
        guard let central, central.state == .poweredOn, connections[id] == nil,
              let device = sighted[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
        else { throw RadarFetchFailure.unreachable }
        let connection = BluetoothConnection(device: device, central: central) { [weak self] in self?.connections[id] = nil }
        connections[id] = connection
        do {
            try await connection.open(service: Self.service)
            return connection
        } catch {
            connection.close()
            throw error
        }
    }

    private func broadcast() {
        guard broadcasts, let peripheral, peripheral.state == .poweredOn, !peripheral.isAdvertising else { return }
        guard hasService else {
            hasService = true
            let service = CBMutableService(type: Self.service, primary: true)
            service.characteristics = RadarProtocol.Characteristic.allCases.map {
                let writes = $0 == .control
                return CBMutableCharacteristic(
                    type: CBUUID(string: $0.rawValue), properties: writes ? .write : .read, value: nil,
                    permissions: writes ? .writeable : .readable
                )
            }
            peripheral.add(service)
            return
        }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service]])
    }
}

extension BluetoothRadio: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn {
            for connection in connections.values { connection.close() }
            sighted = [:]
        }
        delegate?.radioStatusChanged()
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        if sighted.count >= Self.rememberedDevices { sighted = [:] }
        sighted[peripheral.identifier] = peripheral
        delegate?.radioSaw(
            peripheral.identifier, manufacturerData: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
            signal: RSSI.intValue
        )
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connections[peripheral.identifier]?.succeed()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        connections[peripheral.identifier]?.close()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        connections[peripheral.identifier]?.close()
    }
}

extension BluetoothRadio: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn { broadcast() } else {
            hasService = false
            delegate?.radioIsBroadcasting(false)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: (any Error)?) {
        guard error == nil else {
            hasService = false
            delegate?.radioIsBroadcasting(false)
            return
        }
        broadcast()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: (any Error)?) {
        delegate?.radioIsBroadcasting(peripheral.isAdvertising && broadcasts)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard let characteristic = Self.characteristic(of: request), let delegate else {
            return peripheral.respond(to: request, withResult: .attributeNotFound)
        }
        delegate.radioRead(characteristic, offset: request.offset, from: request.central.identifier) { result in
            switch result {
            case .success(let value):
                request.value = value
                peripheral.respond(to: request, withResult: .success)
            case .failure(.badOffset): peripheral.respond(to: request, withResult: .invalidOffset)
            case .failure(.refused): peripheral.respond(to: request, withResult: .unlikelyError)
            }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        let accepted = requests.allSatisfy { request in
            guard let characteristic = Self.characteristic(of: request), let value = request.value, request.offset == 0 else { return false }
            return delegate?.radioWrote(value, to: characteristic, from: request.central.identifier) ?? false
        }
        peripheral.respond(to: first, withResult: accepted ? .success : .unlikelyError)
    }

    private static func characteristic(of request: CBATTRequest) -> RadarProtocol.Characteristic? {
        RadarProtocol.Characteristic.allCases.first { CBUUID(string: $0.rawValue) == request.characteristic.uuid }
    }
}

@MainActor
final class BluetoothConnection: NSObject, RadarConnection {
    private let device: CBPeripheral
    private let central: CBCentralManager
    private let onClose: @MainActor () -> Void
    private var waiting: CheckedContinuation<Data, any Error>?
    private var isClosed = false
    private var characteristics = [RadarProtocol.Characteristic: CBCharacteristic]()

    init(device: CBPeripheral, central: CBCentralManager, onClose: @escaping @MainActor () -> Void) {
        self.device = device
        self.central = central
        self.onClose = onClose
        super.init()
        device.delegate = self
    }

    var attributeLimit: Int { device.maximumWriteValueLength(for: .withoutResponse) + 3 }

    func open(service identifier: CBUUID) async throws {
        try await perform { self.central.connect(self.device) }
        try await perform { self.device.discoverServices([identifier]) }
        guard let service = device.services?.first(where: { $0.uuid == identifier }) else { throw RadarFetchFailure.notStade }
        let wanted = RadarProtocol.Characteristic.allCases
        try await perform { self.device.discoverCharacteristics(wanted.map { CBUUID(string: $0.rawValue) }, for: service) }
        for name in wanted {
            guard let found = service.characteristics?.first(where: { $0.uuid == CBUUID(string: name.rawValue) }) else {
                throw RadarFetchFailure.notStade
            }
            characteristics[name] = found
        }
    }

    func read(_ characteristic: RadarProtocol.Characteristic) async throws -> Data {
        guard let target = characteristics[characteristic] else { throw RadarFetchFailure.notStade }
        return try await perform { self.device.readValue(for: target) }
    }

    func write(_ value: Data, to characteristic: RadarProtocol.Characteristic) async throws {
        guard let target = characteristics[characteristic] else { throw RadarFetchFailure.notStade }
        try await perform { self.device.writeValue(value, for: target, type: .withResponse) }
    }

    func succeed(_ value: Data = Data()) { finish(.success(value)) }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        device.delegate = nil
        if central.state == .poweredOn { central.cancelPeripheralConnection(device) }
        finish(.failure(RadarFetchFailure.unreachable))
        onClose()
    }

    @discardableResult
    private func perform(_ start: () -> Void) async throws -> Data {
        guard !isClosed, waiting == nil else { throw RadarFetchFailure.unreachable }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                waiting = $0
                start()
            }
        } onCancel: {
            Task { @MainActor in self.close() }
        }
    }

    private func finish(_ result: Result<Data, any Error>) {
        let continuation = waiting
        waiting = nil
        continuation?.resume(with: result)
    }

    private func finish(_ error: (any Error)?, _ value: Data = Data()) {
        finish(error.map { .failure($0) } ?? .success(value))
    }
}

extension BluetoothConnection: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) { finish(error) }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) { finish(error) }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        finish(error, characteristic.value ?? Data())
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) { finish(error) }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if invalidatedServices.contains(where: { $0.uuid == CBUUID(string: RadarProtocol.service) }) { close() }
    }
}
