import CoreBluetooth
import Foundation

/// Both a Bluetooth scanner and advertiser, so this phone can originate and relay.
///
/// The service and characteristic UUIDs are BitChat's mainnet values. Frames that
/// do not fit in one write are already fragmented by MeshEngine.
public final class BluetoothMesh: NSObject {
    public let engine: MeshEngine
    public var onEvent: ((MeshEvent) -> Void)?

    public static let serviceUUID = CBUUID(string: "F47B5E2D-4A9E-4C5A-9B3F-8E1D2C3A4B5C")
    public static let characteristicUUID = CBUUID(string: "A1B2C3D4-E5F6-4A5B-8C9D-0E1F2A3B4C5D")

    private let queue = DispatchQueue(label: "meshing.bluetooth")
    private var central: CBCentralManager!
    private var peripheralManager: CBPeripheralManager!
    private var characteristic: CBMutableCharacteristic?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var subscribed: [UUID: CBCentral] = [:]
    private var readyPeripherals = Set<UUID>()
    private var linkCharacteristics: [UUID: CBCharacteristic] = [:]
    private var outgoing: [String: [Data]] = [:]
    private var announceTimer: DispatchSourceTimer?
    private var started = false
    private var ticks = 0
    private var inBackground = false
    private var lastWake = Date.distantPast

    public init(identity: DeviceIdentity) {
        engine = MeshEngine(identity: identity, maxFrameBytes: 180)
        super.init()
        engine.transmit = { [weak self] frame, except in
            self?.write(frame, except: except)
        }
        engine.onEvent = { [weak self] event in
            DispatchQueue.main.async {
                self?.onEvent?(event)
            }
        }
    }

    /// Drops the radio so a wiped phone stops announcing the old keys.
    public func stop() {
        queue.sync {
            announceTimer?.cancel()
            announceTimer = nil
            started = false
            if let central, central.state == .poweredOn {
                central.stopScan()
                for peripheral in peripherals.values {
                    central.cancelPeripheralConnection(peripheral)
                }
            }
            if let peripheralManager, peripheralManager.state == .poweredOn {
                peripheralManager.stopAdvertising()
                peripheralManager.removeAllServices()
            }
            onEvent = nil
            central?.delegate = nil
            peripheralManager?.delegate = nil
            central = nil
            peripheralManager = nil
            peripherals.removeAll()
            subscribed.removeAll()
            readyPeripherals.removeAll()
            linkCharacteristics.removeAll()
            outgoing.removeAll()
        }
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.central = CBCentralManager(
                delegate: self,
                queue: self.queue,
                options: [
                    CBCentralManagerOptionRestoreIdentifierKey: "meshing.central",
                    CBCentralManagerOptionShowPowerAlertKey: true
                ]
            )
            self.peripheralManager = CBPeripheralManager(
                delegate: self,
                queue: self.queue,
                options: [CBPeripheralManagerOptionRestoreIdentifierKey: "meshing.peripheral"]
            )
        }
    }

    public func announce() {
        queue.async { [weak self] in
            self?.engine.announce()
        }
    }

    @discardableResult
    public func sendText(_ text: String, to peerID: Data, messageID: String) -> DeliveryStatus {
        queue.sync {
            engine.sendText(text, to: peerID, messageID: messageID)
        }
    }

    public func sendPayment(
        asset: String,
        note: String,
        signedPayload: Data,
        to peerID: Data,
        messageID: String
    ) {
        queue.async { [weak self] in
            self?.engine.sendPayment(
                asset: asset,
                note: note,
                signedPayload: signedPayload,
                to: peerID,
                messageID: messageID
            )
        }
    }

    public func sendPaymentReceipt(for messageID: String, to peerID: Data) {
        queue.async { [weak self] in
            self?.engine.sendPaymentReceipt(for: messageID, to: peerID)
        }
    }

    @discardableResult
    public func sendGroupNote(
        messageID: String,
        groupID: String,
        title: String,
        senderName: String,
        text: String,
        memberIDs: [Data],
        memberNames: [String],
        to peerID: Data
    ) -> DeliveryStatus {
        queue.sync {
            engine.sendGroupNote(
                messageID: messageID,
                groupID: groupID,
                title: title,
                senderName: senderName,
                text: text,
                memberIDs: memberIDs,
                memberNames: memberNames,
                to: peerID
            )
        }
    }

    public func setNickname(_ nickname: String) {
        queue.async { [weak self] in
            self?.engine.rename(nickname)
        }
    }

    /// A locked phone keeps connections it already has. Pending connects stay
    /// open so iOS can wake the app when that phone comes back into range.
    public func setInBackground(_ background: Bool, done: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async(execute: done)
                return
            }
            self.inBackground = background
            if self.central?.state == .poweredOn {
                if background {
                    self.armPendingConnects()
                } else {
                    self.startScanning()
                    self.engine.announce()
                }
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    private func write(_ frame: Data, except: String?) {
        for id in readyPeripherals where id.uuidString != except {
            outgoing[id.uuidString, default: []].append(frame)
            drainPeripheral(id)
        }
        for id in subscribed.keys where id.uuidString != except {
            outgoing[centralKey(id), default: []].append(frame)
            drainCentral(id)
        }
    }

    private func centralKey(_ id: UUID) -> String { "central-" + id.uuidString }

    private func drainPeripheral(_ id: UUID) {
        guard let peripheral = peripherals[id],
              let link = linkCharacteristics[id],
              readyPeripherals.contains(id) else { return }
        let key = id.uuidString
        let maxWrite = peripheral.maximumWriteValueLength(for: .withoutResponse)
        while peripheral.canSendWriteWithoutResponse {
            guard var queue = outgoing[key], !queue.isEmpty else { return }
            let frame = queue.removeFirst()
            outgoing[key] = queue
            guard maxWrite == 0 || frame.count <= maxWrite else { continue }
            peripheral.writeValue(frame, for: link, type: .withoutResponse)
        }
    }

    private func drainCentral(_ id: UUID) {
        guard let characteristic, subscribed[id] != nil else { return }
        let key = centralKey(id)
        let maxNotify = subscribed[id]?.maximumUpdateValueLength ?? 0
        while var queue = outgoing[key], !queue.isEmpty {
            let frame = queue.removeFirst()
            if maxNotify > 0, frame.count > maxNotify {
                outgoing[key] = queue
                continue
            }
            outgoing[key] = queue
            let sent = peripheralManager.updateValue(frame, for: characteristic, onSubscribedCentrals: [subscribed[id]].compactMap { $0 })
            if !sent {
                var restored = outgoing[key] ?? []
                restored.insert(frame, at: 0)
                outgoing[key] = restored
                return
            }
        }
    }

    private func drainAll() {
        for id in readyPeripherals { drainPeripheral(id) }
        for id in subscribed.keys { drainCentral(id) }
    }

    private func currentFrameLimit() -> Int? {
        var limit: Int?
        func consider(_ value: Int) {
            guard value >= 20 else { return }
            limit = min(limit ?? 512, value)
        }
        for id in readyPeripherals {
            if let peripheral = peripherals[id] {
                consider(peripheral.maximumWriteValueLength(for: .withoutResponse))
            }
        }
        for central in subscribed.values {
            consider(central.maximumUpdateValueLength)
        }
        return limit.map { min(512, $0) }
    }

    private func refreshLinks() {
        if let limit = currentFrameLimit() {
            engine.maxFrameBytes = limit
        }
        let count = readyPeripherals.count + subscribed.count
        engine.setNeighborCount(count)
        let powered = central?.state == .poweredOn
        engine.noteLink(radioOn: powered, linkCount: count)
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(.radio(powered))
        }
    }

    private func startScanning() {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    private func startAdvertising() {
        guard peripheralManager.state == .poweredOn else { return }
        if characteristic == nil {
            let mutable = CBMutableCharacteristic(
                type: Self.characteristicUUID,
                properties: [.read, .write, .writeWithoutResponse, .notify],
                value: nil,
                permissions: [.readable, .writeable]
            )
            characteristic = mutable
            let service = CBMutableService(type: Self.serviceUUID, primary: true)
            service.characteristics = [mutable]
            peripheralManager.removeAllServices()
            peripheralManager.add(service)
            return
        }
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: "Meshing"
        ])
    }

    private func armPendingConnects() {
        guard central.state == .poweredOn else { return }
        for peripheral in peripherals.values where peripheral.state == .disconnected {
            central.connect(peripheral, options: nil)
        }
    }

    /// The announce timer is frozen while iOS has suspended the app. A radio
    /// wake is the chance to retry anything still waiting.
    private func noteWake() {
        guard inBackground else { return }
        let now = Date()
        guard now.timeIntervalSince(lastWake) > 3 else { return }
        lastWake = now
        engine.maintain(now: now)
        engine.announce()
    }

    private func scheduleAnnounces() {
        guard announceTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 3)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.ticks += 1
            self.engine.maintain()
            if self.ticks % 3 == 1 {
                self.engine.announce()
            }
        }
        announceTimer = timer
        timer.resume()
    }
}

extension BluetoothMesh: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            startScanning()
            scheduleAnnounces()
        }
        refreshLinks()
    }

    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            for peripheral in restored {
                peripheral.delegate = self
                peripherals[peripheral.identifier] = peripheral
                if peripheral.state == .disconnected {
                    central.connect(peripheral, options: nil)
                }
            }
        }
        startScanning()
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard peripherals[peripheral.identifier] == nil else { return }
        peripheral.delegate = self
        peripherals[peripheral.identifier] = peripheral
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripherals[peripheral.identifier] = peripheral
        peripheral.discoverServices([Self.serviceUUID])
        refreshLinks()
        noteWake()
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        dropLink(peripheral.identifier)
        peripheral.delegate = self
        peripherals[peripheral.identifier] = peripheral
        refreshLinks()
        if central.state == .poweredOn {
            central.connect(peripheral, options: nil)
        }
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if inBackground, central.state == .poweredOn {
            peripheral.delegate = self
            peripherals[peripheral.identifier] = peripheral
            queue.asyncAfter(deadline: .now() + 3) { [weak self, weak peripheral] in
                guard let self, let peripheral, self.inBackground, peripheral.state == .disconnected else { return }
                self.central.connect(peripheral, options: nil)
            }
            return
        }
        dropLink(peripheral.identifier)
        refreshLinks()
    }

    private func dropLink(_ id: UUID) {
        peripherals[id] = nil
        readyPeripherals.remove(id)
        linkCharacteristics[id] = nil
        outgoing[id.uuidString] = nil
    }
}

extension BluetoothMesh: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
        peripheral.discoverCharacteristics([Self.characteristicUUID], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.characteristicUUID }) else { return }
        linkCharacteristics[peripheral.identifier] = characteristic
        peripheral.setNotifyValue(true, for: characteristic)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if error == nil, characteristic.isNotifying {
            readyPeripherals.insert(peripheral.identifier)
            linkCharacteristics[peripheral.identifier] = characteristic
        } else {
            readyPeripherals.remove(peripheral.identifier)
        }
        refreshLinks()
        engine.announce()
        drainPeripheral(peripheral.identifier)
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        drainPeripheral(peripheral.identifier)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value else { return }
        engine.handleIncoming(value, from: peripheral.identifier.uuidString)
        noteWake()
    }
}

extension BluetoothMesh: CBPeripheralManagerDelegate {
    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn {
            startAdvertising()
            scheduleAnnounces()
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        startAdvertising()
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: "Meshing"
        ])
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        subscribed[central.identifier] = central
        refreshLinks()
        engine.announce()
        noteWake()
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        subscribed[central.identifier] = nil
        outgoing[centralKey(central.identifier)] = nil
        refreshLinks()
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            if let value = request.value {
                engine.handleIncoming(value, from: request.central.identifier.uuidString)
            }
            if request.characteristic.properties.contains(.write) {
                peripheral.respond(to: request, withResult: .success)
            }
        }
        noteWake()
    }

    public func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        drainAll()
    }
}
