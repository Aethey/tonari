@preconcurrency import CoreBluetooth
import Foundation

@MainActor
final class BLECentral: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate,
    CompanionTransport
{
    private let serviceID = CBUUID(string: WireProtocol.service)
    private let stateID = CBUUID(string: WireProtocol.stateCharacteristic)
    private let commandID = CBUUID(string: WireProtocol.commandCharacteristic)
    private var central: CBCentralManager?
    private var requested: TransportRequest = .idle
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var closing = false
    private var stateCharacteristic: CBCharacteristic?
    private var commandCharacteristic: CBCharacteristic?
    private var ready = false
    private var reassembly = MessageReassembler()
    private var fallbackScanTask: Task<Void, Never>?
    private var cleanupAt: ContinuousClock.Instant?
    private var cleanupTask: Task<Void, Never>?
    private var messageID: UInt32 = 0
    private var writes: [Data] = []

    var onEvent: ((TransportEvent) -> Void)?
    var canSendLowPriority: Bool { writes.isEmpty }

    func request(_ request: TransportRequest) {
        if requested != request { cancelFallbackScan() }
        requested = request
        if central == nil, request != .idle {
            central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        drive()
    }

    func send(_ message: Data) throws {
        guard ready, let peripheral, let commandCharacteristic, peripheral.state == .connected else {
            throw LinkFailure.unavailable
        }
        // Keep every frame within a single ATT Write Request, including on small MTUs.
        let writeLimit = min(
            peripheral.maximumWriteValueLength(for: .withResponse),
            peripheral.maximumWriteValueLength(for: .withoutResponse))
        let frames = try MessageFragments.encode(
            message,
            messageID: messageID,
            writeLimit: writeLimit
        )
        guard writes.count + frames.count <= MessageFragments.maxChunkCount else { throw LinkFailure.writing }
        messageID &+= 1
        let shouldBegin = writes.isEmpty
        writes.append(contentsOf: frames)
        if shouldBegin { writeNext(to: peripheral, characteristic: commandCharacteristic) }
    }

    private func drive() {
        guard let central, central.state == .poweredOn, !closing else { return }
        if let peripheral {
            if requested != .connect(peripheral.identifier) { cancel(peripheral, using: central) }
            return
        }
        switch requested {
        case .idle:
            central.stopScan()
            peripherals.removeAll()
        case .discover:
            if !central.isScanning { central.scanForPeripherals(withServices: [serviceID]) }
        case .connect(let id):
            if let target = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first {
                open(target, using: central)
            } else {
                startFallbackScan(for: id, using: central)
            }
        }
    }

    private func startFallbackScan(for id: UUID, using central: CBCentralManager) {
        if !central.isScanning { central.scanForPeripherals(withServices: [serviceID]) }
        guard fallbackScanTask == nil else { return }
        fallbackScanTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, !Task.isCancelled, requested == .connect(id), peripheral == nil else { return }
            fallbackScanTask = nil
            request(.idle)
            onEvent?(.closed(.notFound))
        }
    }

    private func cancelFallbackScan() {
        fallbackScanTask?.cancel()
        fallbackScanTask = nil
    }

    private func open(_ target: CBPeripheral, using central: CBCentralManager) {
        cancelFallbackScan()
        central.stopScan()
        peripherals.removeAll()
        peripheral = target
        target.delegate = self
        central.connect(target)
    }

    private func cancel(_ peripheral: CBPeripheral, using central: CBCentralManager) {
        closing = true
        resetChannel()
        central.cancelPeripheralConnection(peripheral)
    }

    private func fail(_ failure: LinkFailure) {
        guard let peripheral, let central, !closing else { return }
        requested = .idle
        cancel(peripheral, using: central)
        onEvent?(.closed(failure))
    }

    private func finish(_ device: CBPeripheral, failure: LinkFailure?) {
        guard device === peripheral else { return }
        let wasClosing = closing
        releasePeripheral()
        if !wasClosing {
            requested = .idle
            onEvent?(.closed(failure))
        }
        drive()
    }

    private func releasePeripheral() {
        peripheral?.delegate = nil
        peripheral = nil
        closing = false
        resetChannel()
    }

    private func resetChannel() {
        ready = false
        stateCharacteristic = nil
        commandCharacteristic = nil
        reassembly = MessageReassembler()
        messageID = 0
        writes.removeAll()
        cleanupTask?.cancel()
        cleanupTask = nil
        cleanupAt = nil
    }

    private func scheduleFragmentCleanup() {
        let nextExpiry = reassembly.nextExpiry
        guard nextExpiry != cleanupAt else { return }
        cleanupAt = nextExpiry
        cleanupTask?.cancel()
        cleanupTask = nil
        guard let nextExpiry else { return }
        cleanupTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: nextExpiry) } catch { return }
            guard let self, !Task.isCancelled else { return }
            cleanupTask = nil
            cleanupAt = nil
            reassembly.pruneExpired()
            scheduleFragmentCleanup()
        }
    }

    private func writeNext(to peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        guard let frame = writes.first else { return }
        peripheral.writeValue(frame, for: characteristic, type: .withResponse)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let availability: BluetoothAvailability
        switch central.state {
        case .poweredOn: availability = .ready
        case .poweredOff: availability = .poweredOff
        case .unauthorized: availability = .unauthorized
        case .unsupported: availability = .unsupported
        case .unknown, .resetting: availability = .starting
        @unknown default: availability = .starting
        }
        if availability != .ready {
            cancelFallbackScan()
            releasePeripheral()
            peripherals.removeAll()
        }
        onEvent?(.availability(availability))
        drive()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi _: NSNumber
    ) {
        switch requested {
        case .connect(let id) where id == peripheral.identifier && self.peripheral == nil && !closing:
            open(peripheral, using: central)
        case .discover:
            guard peripherals[peripheral.identifier] != nil || peripherals.count < 32 else { return }
            peripherals[peripheral.identifier] = peripheral
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
            onEvent?(.discovered(CompanionDevice(id: peripheral.identifier, name: name ?? "")))
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral, !closing else { return }
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finish(peripheral, failure: .unavailable)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        finish(peripheral, failure: error == nil ? nil : .unavailable)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral, !closing else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            fail(.incompatible)
            return
        }
        peripheral.discoverCharacteristics([stateID, commandID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, !closing, service.uuid == serviceID else { return }
        guard error == nil,
            let state = service.characteristics?.first(where: { $0.uuid == stateID }),
            let command = service.characteristics?.first(where: { $0.uuid == commandID }),
            state.properties.contains([.read, .notify]), command.properties.contains(.write)
        else {
            fail(.incompatible)
            return
        }
        stateCharacteristic = state
        commandCharacteristic = command
        peripheral.setNotifyValue(true, for: state)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, !closing, characteristic === stateCharacteristic else { return }
        guard error == nil, characteristic.isNotifying else {
            fail(.subscription)
            return
        }
        guard !ready else { return }
        ready = true
        onEvent?(.ready(peripheral.identifier))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, ready, characteristic === stateCharacteristic else { return }
        guard error == nil else {
            fail(.subscription)
            return
        }
        guard let bytes = characteristic.value else { return }
        let message = try? reassembly.receive(bytes)
        scheduleFragmentCleanup()
        if let message { onEvent?(.received(message)) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, ready, characteristic === commandCharacteristic, !writes.isEmpty else { return }
        guard error == nil else {
            fail(.writing)
            return
        }
        writes.removeFirst()
        writeNext(to: peripheral, characteristic: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === self.peripheral, invalidatedServices.contains(where: { $0.uuid == serviceID }) else { return }
        fail(.incompatible)
    }
}
