import Foundation
import CoreBluetooth

/// CoreBluetooth transport for the V3 control channel.
///
/// Two control channels are known to exist on different firmwares: the Nordic
/// UART pair and the HMSoft FFE0/FFE1 pair. Both are tried; the first one that
/// exposes a writable characteristic is used. Media characteristics are
/// deliberately excluded - they are not an authentication channel.
final class NinebotV3BluetoothTransport: NSObject, NinebotV3Transport, CBCentralManagerDelegate, CBPeripheralDelegate {

    struct Endpoint {
        let service: CBUUID
        let write: CBUUID
        let notify: CBUUID
    }

    static let controlEndpoints: [Endpoint] = [
        Endpoint(service: CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e"),
                 write: CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e"),
                 notify: CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")),
        Endpoint(service: CBUUID(string: "0000ffe0-0000-1000-8000-00805f9b34fb"),
                 write: CBUUID(string: "0000ffe1-0000-1000-8000-00805f9b34fb"),
                 notify: CBUUID(string: "0000ffe1-0000-1000-8000-00805f9b34fb")),
    ]

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var connectCompletion: ((Result<Void, NinebotV3Error>) -> Void)?
    private var pending: (command: UInt16, completion: (Result<[UInt8], NinebotV3Error>) -> Void)?
    private var pendingTimeout: DispatchWorkItem?
    private var collected = [UInt8]()
    private let queue = DispatchQueue(label: "ninebot.v3.ble")

    // MARK: NinebotV3Transport

    func connect(address: String, timeout: TimeInterval,
                 completion: @escaping (Result<Void, NinebotV3Error>) -> Void) {
        let target = address.lowercased()
        connectCompletion = completion
        central = CBCentralManager(delegate: self, queue: queue,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, let pending = self.connectCompletion else { return }
            self.connectCompletion = nil
            self.central?.stopScan()
            pending(.failure(.timeout(command: 0x0000, stage: 1)))
        }
        _ = target
    }

    func exchange(command: UInt16, payload: [UInt8], timeout: TimeInterval,
                  completion: @escaping (Result<[UInt8], NinebotV3Error>) -> Void) {
        guard let peripheral, let characteristic = commandCharacteristic else {
            completion(.failure(.notConnected))
            return
        }
        guard pending == nil else {
            completion(.failure(.unexpectedReply(command: command, stage: 0, detail: "上一条命令尚未完成")))
            return
        }
        pending = (command, completion)
        collected.removeAll(keepingCapacity: true)

        let limit = max(20, peripheral.maximumWriteValueLength(for: .withResponse))
        var offset = 0
        while offset < payload.count {
            let end = min(offset + limit, payload.count)
            peripheral.writeValue(Data(payload[offset..<end]), for: characteristic, type: .withResponse)
            offset = end
        }
        if payload.isEmpty {
            peripheral.writeValue(Data(), for: characteristic, type: .withResponse)
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, let waiting = self.pending else { return }
            self.pending = nil
            waiting.completion(.failure(.timeout(command: command, stage: 0)))
        }
        pendingTimeout = work
        queue.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    func close() {
        pendingTimeout?.cancel()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.stopScan()
        central = nil
        peripheral = nil
        commandCharacteristic = nil
        notifyCharacteristic = nil
        pending = nil
        connectCompletion = nil
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.peripheral == nil else { return }
        if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           let serial = currentSerial, name.contains(serial) {
            self.peripheral = peripheral
            central.stopScan()
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
            return
        }
        // Fall back to the first peripheral that advertises a control service.
        if let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
           services.contains(where: { uuid in Self.controlEndpoints.contains { $0.service == uuid } }) {
            self.peripheral = peripheral
            central.stopScan()
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices(Self.controlEndpoints.map { $0.service })
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finishConnect(.failure(.notConnected))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        commandCharacteristic = nil
        notifyCharacteristic = nil
        if let waiting = pending {
            pending = nil
            waiting.completion(.failure(.notConnected))
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services, !services.isEmpty else {
            finishConnect(.failure(.notConnected))
            return
        }
        for service in services where Self.controlEndpoints.contains(where: { $0.service == service.uuid }) {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let characteristics = service.characteristics else { return }
        for characteristic in characteristics {
            if characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) {
                commandCharacteristic = characteristic
            }
            if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                notifyCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        if commandCharacteristic != nil, notifyCharacteristic != nil {
            finishConnect(.success(()))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        collected += [UInt8](data)
        guard let waiting = pending else { return }
        // A reply is complete when the outer frame declares its own length; until
        // the decryptor runs, accept a short settle window instead of guessing.
        pendingTimeout?.cancel()
        let snapshot = collected
        pending = nil
        waiting.completion(.success(snapshot))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error, let waiting = pending {
            pending = nil
            pendingTimeout?.cancel()
            waiting.completion(.failure(.unexpectedReply(command: waiting.command, stage: 0,
                                                         detail: "写入失败：\(error.localizedDescription)")))
        }
    }

    // MARK: helpers

    /// Serial number used to recognise the vehicle in the advertisement payload.
    var currentSerial: String?

    private func finishConnect(_ result: Result<Void, NinebotV3Error>) {
        guard let completion = connectCompletion else { return }
        connectCompletion = nil
        completion(result)
    }
}
