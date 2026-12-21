@preconcurrency import CoreBluetooth
import Foundation
import Observation
import SystemConfiguration

@Observable
final class TonariPeripheral: NSObject, CBPeripheralManagerDelegate {
    enum Status: String {
        case stopped, starting, off, unauthorized, unsupported, advertising, failed

        var localizationKey: String { "bluetooth.\(rawValue)" }
    }

    private struct Outgoing {
        let payload: Data
        let secure: Bool
    }

    private struct Transfer {
        enum Kind { case control, snapshot, taskDetail, dailyReport, profileSync }
        let chunks: [Data]
        let expires: Date
        let kind: Kind
        var index = 0
    }

    private struct PairOffer {
        let secret: Data
        let expires: Date
    }

    private final class Peer {
        let central: CBCentral
        var inbound = BLEReassembler()
        var challenge: PairingSecurity.Challenge?
        var channel: PairingSecurity.Channel?
        var control: [Outgoing] = []
        var snapshot: Data?
        var detailWatch: (taskId: String, requestId: String)?
        var taskDetail: Data?
        var lastTaskDetail: TaskDetailMessage?
        var dailyReport: Data?
        var profileSync: Outgoing?
        var profileSyncVersion: Int?
        var transfer: Transfer?
        var lastRead: (data: Data, expires: Date)?
        var nextChallengeAt = Date.distantPast

        init(_ central: CBCentral) {
            self.central = central
        }

        func resetAuthentication() {
            inbound = BLEReassembler()
            challenge = nil
            channel = nil
            control.removeAll()
            snapshot = nil
            detailWatch = nil
            taskDetail = nil
            lastTaskDetail = nil
            dailyReport = nil
            profileSync = nil
            profileSyncVersion = nil
            transfer = nil
            lastRead = nil
            nextChallengeAt = .distantPast
        }
    }

    private static let serviceID = CBUUID(string: "A6E10000-7F31-4C21-9B62-73E01A620001")
    private static let stateID = CBUUID(string: "A6E10001-7F31-4C21-9B62-73E01A620001")
    private static let commandID = CBUUID(string: "A6E10002-7F31-4C21-9B62-73E01A620001")

    let deviceID: String
    private(set) var status: Status = .stopped
    private(set) var pairingCode: String?
    private(set) var pairedPhoneID: String?
    private(set) var roomWeather: WindowWeather?
    private(set) var connectedPhoneID: String?
    private(set) var keychainAvailable = true

    @ObservationIgnored var diagnose: ((String, String?) -> Void)?
    @ObservationIgnored var taskDetailProvider: ((String) -> TaskDetail?)?
    @ObservationIgnored var dailyReportProvider: ((DailyQuery, DateInterval) -> DailyReportMessage)?
    @ObservationIgnored var crossingHello: ((UInt64?) -> Void)?
    @ObservationIgnored var crossingCommand: ((CrossingCommand) -> Void)?
    @ObservationIgnored var crossingDisconnected: (() -> Void)?
    @ObservationIgnored var profileSyncReply: ((ProfileSyncWire.Reply) -> Void)?
    @ObservationIgnored var profileSyncDisconnected: (() -> Void)?
    @ObservationIgnored private var manager: CBPeripheralManager?
    @ObservationIgnored private var service: CBMutableService?
    @ObservationIgnored private var stateCharacteristic: CBMutableCharacteristic?
    @ObservationIgnored private var peers: [UUID: Peer] = [:]
    @ObservationIgnored private var currentPhone: PairedPhone?
    @ObservationIgnored private var pairingOffer: PairOffer?
    @ObservationIgnored private var credentialGeneration = UUID()
    @ObservationIgnored private var expiryTimer: Timer?
    @ObservationIgnored private var authenticatedCentral: UUID?
    @ObservationIgnored private var snapshot: StateSnapshot?
    @ObservationIgnored private var outboundID: UInt32 = 0
    @ObservationIgnored private var transmitBlocked = false
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let profileEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }()

    init(deviceID: String) {
        self.deviceID = deviceID
        super.init()
        loadPairing()
    }

    var enabled: Bool { status != .stopped }
    var advertisedName: String { "Tonari\(deviceID.prefix(4).uppercased())" }
    func sendCrossing(_ state: CrossingState) {
        guard let authenticatedCentral, let peer = peers[authenticatedCentral], peer.channel != nil else { return }
        enqueue(state, for: peer)
    }

    var canSyncProfile: Bool {
        guard let authenticatedCentral, let peer = peers[authenticatedCentral], peer.channel != nil else { return false }
        return peer.profileSyncVersion == ProfileSyncWire.version
    }

    func sendProfileSync(_ packet: ProfileSyncWire.Packet) -> Bool {
        guard let authenticatedCentral, let peer = peers[authenticatedCentral], canSyncProfile,
              let payload = try? profileEncoder.encode(packet), payload.count <= 2_990 else { return false }
        let outgoing = Outgoing(payload: payload, secure: true)
        if packet.stage == .cancel {
            peer.profileSync = nil
            guard peer.control.count < 12 else { return false }
            peer.control.append(outgoing)
        } else {
            guard peer.profileSync == nil else { return false }
            peer.profileSync = outgoing
        }
        flush()
        return true
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard manager == nil else { return }
            loadPairing()
            status = .starting
            manager = CBPeripheralManager(delegate: self, queue: .main)
        } else {
            closePairing()
            clearConnections()
            if let manager, manager.state == .poweredOn {
                manager.stopAdvertising()
                manager.removeAllServices()
            }
            manager?.delegate = nil
            manager = nil
            service = nil
            stateCharacteristic = nil
            status = .stopped
        }
    }

    func beginPairing() {
        guard status == .advertising else { return }
        loadPairing()
        guard currentPhone == nil, keychainAvailable else { return }
        guard let secret = PairingSecurity.randomBytes(32) else {
            report("diagnostic.randomUnavailable")
            return
        }
        closePairing()
        pairingOffer = PairOffer(secret: secret, expires: Date().addingTimeInterval(120))
        pairingCode = PairingSecurity.encode(secret)
        scheduleExpiry()
        report("diagnostic.pairingOpened")
    }

    func closePairing() {
        clearPairingOffer()
        scheduleExpiry()
    }

    private func clearPairingOffer() {
        if pairingOffer != nil { report("diagnostic.pairingClosed") }
        pairingOffer = nil
        pairingCode = nil
        for peer in peers.values where peer.challenge?.mode == .pair {
            peer.challenge = nil
        }
    }

    func forgetPhone() {
        revokeAuthentication()
        do {
            try PairingStore.remove()
            currentPhone = nil
            pairedPhoneID = nil
            keychainAvailable = true
            report("diagnostic.unpaired")
        } catch {
            keychainAvailable = false
            report("diagnostic.keychainDelete")
        }
    }

    private func expire(_ now: Date) {
        if let offer = pairingOffer, offer.expires <= now { clearPairingOffer() }
        for peer in peers.values {
            if let challenge = peer.challenge, challenge.expires <= now { peer.challenge = nil }
            if let read = peer.lastRead, read.expires <= now { peer.lastRead = nil }
        }
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        var deadlines = peers.values.flatMap { [$0.challenge?.expires, $0.lastRead?.expires].compactMap { $0 } }
        if let offer = pairingOffer { deadlines.append(offer.expires) }
        let deadline = deadlines.min()
        if let expiryTimer, expiryTimer.isValid, expiryTimer.fireDate == deadline { return }
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(0, deadline.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.expire(Date()) }
        }
        timer.fireDate = deadline
        expiryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func publish(_ snapshot: StateSnapshot, discardPendingSnapshot: Bool) {
        self.snapshot = snapshot
        if let authenticatedCentral, let peer = peers[authenticatedCentral] {
            if discardPendingSnapshot {
                if let transfer = peer.transfer, transfer.kind != .control, transfer.kind != .profileSync {
                    peer.transfer = nil
                }
                peer.lastRead = nil
                peer.taskDetail = nil
                peer.lastTaskDetail = nil
                peer.dailyReport = nil
                scheduleExpiry()
            }
            queueTaskDetail(for: peer)
            enqueueSnapshot(for: peer)
        }
    }

    func refreshTaskDetail() {
        guard let authenticatedCentral, let peer = peers[authenticatedCentral], peer.detailWatch != nil else { return }
        queueTaskDetail(for: peer)
        flush()
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        if peripheral.state == .poweredOn {
            installService(on: peripheral)
            return
        }
        service = nil
        stateCharacteristic = nil
        closePairing()
        clearConnections()
        switch peripheral.state {
        case .poweredOff: status = .off
        case .unsupported: status = .unsupported
        case .unauthorized: status = .unauthorized
        default: status = .starting
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager, service === self.service else { return }
        guard error == nil else {
            self.service = nil
            stateCharacteristic = nil
            status = .failed
            report("diagnostic.serviceRegistration")
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceID],
            CBAdvertisementDataLocalNameKey: advertisedName
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        status = error == nil ? .advertising : .failed
        report(error == nil ? "diagnostic.advertisingStarted" : "diagnostic.advertisingFailed")
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic
    ) {
        guard peripheral === manager, characteristic.uuid == Self.stateID,
              peers[central.identifier] != nil || peers.count < 8 else { return }
        if authenticatedCentral == central.identifier { resetAuthenticatedPeer() }
        peers[central.identifier] = Peer(central)
        scheduleExpiry()
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        guard peripheral === manager, characteristic.uuid == Self.stateID else { return }
        if authenticatedCentral == central.identifier {
            resetAuthenticatedPeer()
            report("diagnostic.iPhoneUnsubscribed")
        }
        peers.removeValue(forKey: central.identifier)
        scheduleExpiry()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard peripheral === manager else { return }
        guard request.characteristic.uuid == Self.stateID else {
            peripheral.respond(to: request, withResult: .readNotPermitted)
            return
        }
        let id = request.central.identifier
        guard id == authenticatedCentral, let peer = peers[id], peer.channel != nil else {
            peripheral.respond(to: request, withResult: .insufficientAuthorization)
            return
        }

        let now = Date()
        if request.offset == 0 {
            peer.lastRead = readFrame(for: peer).map { ($0, now.addingTimeInterval(10)) }
            scheduleExpiry()
        }
        guard let read = peer.lastRead, read.expires > now else {
            peripheral.respond(to: request, withResult: request.offset == 0 ? .unlikelyError : .invalidOffset)
            return
        }
        guard request.offset <= read.data.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = Data(read.data.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard peripheral === manager, let first = requests.first else { return }
        let centralID = first.central.identifier
        guard let peer = peers[centralID] else {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        var inbound = peer.inbound
        var messages: [Data] = []
        let now = Date()

        for request in requests {
            guard request.central.identifier == centralID, request.characteristic.uuid == Self.commandID else {
                peripheral.respond(to: first, withResult: .writeNotPermitted)
                return
            }
            guard request.offset == 0 else {
                peripheral.respond(to: first, withResult: .invalidOffset)
                return
            }
            guard let value = request.value, let chunk = BLEFrame.Chunk(value) else {
                peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
                return
            }
            switch inbound.receive(chunk, now: now) {
            case .partial: break
            case let .complete(data): messages.append(data)
            case .invalid:
                peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
                return
            }
        }

        peer.inbound = inbound
        peripheral.respond(to: first, withResult: .success)
        if !messages.isEmpty {
            for data in messages { handle(data, from: peer, now: now) }
            scheduleExpiry()
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        transmitBlocked = false
        flush()
    }

    private func installService(on peripheral: CBPeripheralManager) {
        guard service == nil else { return }
        status = .starting
        // GATT carries the handshake. Reads and snapshots are protected by the application session.
        let state = CBMutableCharacteristic(
            type: Self.stateID, properties: [.read, .notify],
            value: nil, permissions: [.readable]
        )
        let command = CBMutableCharacteristic(
            type: Self.commandID, properties: [.write],
            value: nil, permissions: [.writeable]
        )
        let service = CBMutableService(type: Self.serviceID, primary: true)
        service.characteristics = [state, command]
        stateCharacteristic = state
        self.service = service
        peripheral.add(service)
    }

    private func handle(_ data: Data, from peer: Peer, now: Date) {
        let decoder = JSONDecoder()
        if peer.channel != nil {
            guard let plaintext = peer.channel?.openCommand(data),
                  let command = try? decoder.decode(BLECommand.self, from: plaintext),
                  command.protocolVersion == BLEFrame.version else { return }
            if let version = command.profileSyncVersion { peer.profileSyncVersion = version }
            switch command.type {
            case "get_snapshot":
                if let taskID = command.detailTaskId {
                    if taskID.isEmpty {
                        setDetailWatch(nil, for: peer)
                    } else if taskID.utf8.count == 32, taskID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                              let requestID = command.detailRequestId, UUID(uuidString: requestID) != nil {
                        setDetailWatch((taskID, requestID), for: peer)
                    }
                }
                queueTaskDetail(for: peer, resend: true)
                enqueueSnapshot(for: peer)
            case "ping":
                queueTaskDetail(for: peer, resend: true)
                enqueue(BLEReply(type: "pong", latestSequence: snapshot?.sequence), for: peer)
                if command.crossingVersion == 1, peer.central.identifier == authenticatedCentral {
                    if command.updateWeather == true, roomWeather != command.roomWeather { roomWeather = command.roomWeather }
                    crossingHello?(command.crossingRevision)
                }
            case "crossing":
                guard peer.central.identifier == authenticatedCentral, let crossing = command.crossing else { return }
                crossingCommand?(crossing)
            case "get_daily_report":
                guard let query = command.daily, let day = query.interval(at: now),
                      let report = dailyReportProvider?(query, day),
                      let payload = try? encoder.encode(report), payload.count <= 2_990 else { return }
                peer.dailyReport = payload
                flush()
            case "profile_sync_reply":
                guard peer.central.identifier == authenticatedCentral,
                      let reply = command.profileSyncReply else { return }
                profileSyncReply?(reply)
            default: fail("unsupported_command", for: peer)
            }
            return
        }

        guard let command = try? decoder.decode(BLECommand.self, from: data),
              command.protocolVersion == BLEFrame.version else { return }
        switch (command.type, command.proof) {
        case ("pair_request", nil): beginChallenge(command, .pair, for: peer, now: now)
        case ("authenticate", nil): beginChallenge(command, .resume, for: peer, now: now)
        case let ("authenticate", proof?): finishChallenge(command, proof: proof, for: peer, now: now)
        case ("get_snapshot", _), ("get_daily_report", _), ("ping", _), ("sealed", _):
            fail("authentication_required", for: peer)
        default: fail("unsupported_command", for: peer)
        }
    }

    private func beginChallenge(_ command: BLECommand, _ mode: PairingSecurity.Mode, for peer: Peer, now: Date) {
        guard now >= peer.nextChallengeAt else { return }
        peer.nextChallengeAt = now.addingTimeInterval(0.5)
        peer.challenge = nil

        guard let clientID = command.clientId, UUID(uuidString: clientID)?.uuidString.lowercased() == clientID,
              let nonce = command.clientNonce, PairingSecurity.decode(nonce, size: 16) != nil else {
            fail("authentication_failed", for: peer)
            return
        }
        guard keychainAvailable else { fail("storage_unavailable", for: peer); return }

        let secret: Data
        switch mode {
        case .pair:
            guard let offer = pairingOffer, offer.expires > now else { fail("pairing_closed", for: peer); return }
            guard currentPhone == nil else { fail("pairing_unavailable", for: peer); return }
            secret = offer.secret
        case .resume:
            guard let phone = currentPhone, phone.clientID == clientID else { fail("not_paired", for: peer); return }
            secret = phone.secret
        }
        guard let server = PairingSecurity.randomBytes(16) else { fail("pairing_unavailable", for: peer); return }
        let challenge = PairingSecurity.Challenge(
            mode: mode, deviceID: deviceID, clientID: clientID, clientNonce: nonce,
            serverNonce: PairingSecurity.encode(server), secret: secret, expires: now.addingTimeInterval(20),
            credentialGeneration: credentialGeneration
        )
        peer.challenge = challenge
        enqueue(BLEReply(
            type: "auth_challenge", deviceId: deviceID, serverNonce: challenge.serverNonce, proof: challenge.serverProof()
        ), for: peer)
    }

    private func finishChallenge(_ command: BLECommand, proof: String, for peer: Peer, now: Date) {
        let pending = peer.challenge
        peer.challenge = nil
        guard let challenge = pending, challenge.expires > now, keychainAvailable,
              challenge.credentialGeneration == credentialGeneration,
              command.clientId == challenge.clientID else {
            fail("authentication_failed", for: peer)
            return
        }
        switch challenge.mode {
        case .pair:
            guard currentPhone == nil, let offer = pairingOffer,
                  offer.expires > now, offer.secret == challenge.secret else {
                fail("pairing_closed", for: peer)
                return
            }
        case .resume:
            guard let phone = currentPhone, phone.clientID == challenge.clientID,
                  phone.secret == challenge.secret else {
                fail("not_paired", for: peer)
                return
            }
        }
        guard challenge.verify(proof),
              let channel = PairingSecurity.Channel(challenge: challenge) else {
            fail("authentication_failed", for: peer)
            return
        }

        if challenge.mode == .pair {
            do {
                let phone = PairedPhone(clientID: challenge.clientID, secret: challenge.secret)
                try PairingStore.store(phone)
                credentialGeneration = UUID()
                currentPhone = phone
                pairedPhoneID = phone.clientID
                closePairing()
            } catch {
                keychainAvailable = false
                fail("storage_unavailable", for: peer)
                if let keychainError = error as? PairingStore.KeychainError {
                    report("diagnostic.keychainWriteStatus", argument: String(keychainError.status))
                } else {
                    report("diagnostic.keychainWrite")
                }
                return
            }
        }

        resetAuthenticatedPeer()
        peer.control.removeAll()
        setDetailWatch(nil, for: peer)
        peer.dailyReport = nil
        peer.transfer = nil
        peer.channel = channel
        authenticatedCentral = peer.central.identifier
        connectedPhoneID = challenge.clientID
        let localName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        let displayName = localName.flatMap { CodexRollout.displayText($0, maxBytes: 80) }
        enqueue(BLEReply(type: "auth_result", deviceId: deviceID, deviceName: displayName, paired: true), for: peer)
        enqueueSnapshot(for: peer)
        report(challenge.mode == .pair ? "diagnostic.paired" : "diagnostic.reauthenticated")
    }

    private func enqueue<T: Encodable>(_ message: T, for peer: Peer) {
        guard peer.control.count < 12, let payload = try? encoder.encode(message) else { return }
        peer.control.append(Outgoing(payload: payload, secure: peer.channel != nil))
        flush()
    }

    private func enqueueSnapshot(for peer: Peer) {
        guard peer.channel != nil, let snapshot,
              let encoded = snapshot.notificationData(using: encoder) else { return }
        peer.snapshot = encoded
        flush()
    }

    private func setDetailWatch(_ watch: (taskId: String, requestId: String)?, for peer: Peer) {
        guard watch?.taskId != peer.detailWatch?.taskId || watch?.requestId != peer.detailWatch?.requestId else { return }
        peer.detailWatch = watch
        peer.taskDetail = nil
        peer.lastTaskDetail = nil
        if peer.transfer?.kind == .taskDetail { peer.transfer = nil }
    }

    private func queueTaskDetail(for peer: Peer, resend: Bool = false) {
        guard peer.channel != nil, let watch = peer.detailWatch else { return }
        let message = TaskDetailMessage(taskId: watch.taskId, requestId: watch.requestId, detail: taskDetailProvider?(watch.taskId))
        guard resend || peer.lastTaskDetail != message, let data = try? encoder.encode(message) else { return }
        peer.lastTaskDetail = message
        peer.taskDetail = data
    }

    private func fail(_ code: String, for peer: Peer) {
        enqueue(BLEReply(type: "error", code: code), for: peer)
    }

    private func flush() {
        guard !transmitBlocked, let manager, manager.state == .poweredOn, let stateCharacteristic else { return }
        let now = Date()
        for peer in peers.values {
            if let inProgress = peer.transfer, inProgress.expires <= now {
                peer.transfer = nil
                if inProgress.kind == .snapshot, peer.snapshot == nil, let snapshot {
                    peer.snapshot = snapshot.notificationData(using: encoder)
                } else if inProgress.kind == .taskDetail, peer.taskDetail == nil, let latest = peer.lastTaskDetail {
                    peer.taskDetail = try? encoder.encode(latest)
                }
            }
            while let transfer = peer.transfer ?? nextTransfer(for: peer, now: now) {
                let frame = transfer.chunks[transfer.index]
                guard manager.updateValue(frame, for: stateCharacteristic, onSubscribedCentrals: [peer.central]) else {
                    peer.transfer = transfer
                    transmitBlocked = true
                    return
                }
                var remaining = transfer
                remaining.index += 1
                peer.transfer = remaining.index < transfer.chunks.count ? remaining : nil
            }
        }
    }

    private func nextTransfer(for peer: Peer, now: Date) -> Transfer? {
        let next: Outgoing
        let kind: Transfer.Kind
        if !peer.control.isEmpty {
            next = peer.control.removeFirst()
            kind = .control
        } else if let detail = peer.taskDetail {
            peer.taskDetail = nil
            next = Outgoing(payload: detail, secure: true)
            kind = .taskDetail
        } else if let snapshot = peer.snapshot {
            peer.snapshot = nil
            next = Outgoing(payload: snapshot, secure: true)
            kind = .snapshot
        } else if let dailyReport = peer.dailyReport {
            peer.dailyReport = nil
            next = Outgoing(payload: dailyReport, secure: true)
            kind = .dailyReport
        } else if let profileSync = peer.profileSync {
            peer.profileSync = nil
            next = profileSync
            kind = .profileSync
        } else {
            return nil
        }

        let message = next.secure ? peer.channel?.seal(next.payload) : next.payload
        guard let message, let frames = BLEFrame.split(
            message, id: nextMessageID(), maxLength: peer.central.maximumUpdateValueLength
        ) else {
            report("diagnostic.bleFrameTooShort")
            return nil
        }
        return Transfer(chunks: frames, expires: now.addingTimeInterval(14), kind: kind)
    }

    private func readFrame(for peer: Peer) -> Data? {
        guard let snapshot, let data = try? encoder.encode(snapshot),
              let sealed = peer.channel?.seal(data, forRead: true) else { return nil }
        if let frame = singleFrame(sealed) { return frame }
        guard let compact = try? encoder.encode(snapshot.compactForRead()),
              let compactSealed = peer.channel?.seal(compact, forRead: true) else { return nil }
        return singleFrame(compactSealed)
    }

    private func singleFrame(_ data: Data) -> Data? {
        guard data.count <= BLEFrame.attributeLimit - BLEFrame.headerSize else { return nil }
        return BLEFrame.split(data, id: nextMessageID(), maxLength: BLEFrame.attributeLimit)?.first
    }

    private func nextMessageID() -> UInt32 {
        outboundID &+= 1
        return outboundID
    }

    private func loadPairing() {
        do {
            let phone = try PairingStore.load()
            if currentPhone != phone { revokeAuthentication() }
            currentPhone = phone
            pairedPhoneID = phone?.clientID
            keychainAvailable = true
        } catch {
            revokeAuthentication()
            keychainAvailable = false
            report("diagnostic.keychainRead")
        }
    }

    private func report(_ key: String, argument: String? = nil) {
        diagnose?(key, argument)
    }

    private func resetAuthenticatedPeer() {
        let hadConnection = authenticatedCentral != nil
        if let id = authenticatedCentral, let peer = peers[id] {
            peer.resetAuthentication()
        }
        authenticatedCentral = nil
        roomWeather = nil
        connectedPhoneID = nil
        if hadConnection {
            transmitBlocked = false
            crossingDisconnected?()
            profileSyncDisconnected?()
        }
    }

    private func revokeAuthentication() {
        clearPairingOffer()
        credentialGeneration = UUID()
        resetAuthenticatedPeer()
        for peer in peers.values { peer.resetAuthentication() }
        scheduleExpiry()
    }

    private func clearConnections() {
        resetAuthenticatedPeer()
        peers.removeAll()
        transmitBlocked = false
        scheduleExpiry()
    }
}
