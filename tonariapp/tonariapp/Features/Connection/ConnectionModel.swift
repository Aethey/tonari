import Foundation
import Observation

enum ConnectionPhase: String, Equatable {
    case offline, discovering, connecting, awaitingCode, authenticating, syncing, live, retrying

    var titleKey: String { "connection.phase.\(rawValue)" }
}

@MainActor
@Observable
final class ConnectionModel {
    private(set) var phase: ConnectionPhase = .offline
    private(set) var availability: BluetoothAvailability?
    private(set) var devices: [CompanionDevice] = []
    private(set) var selected: CompanionDevice?
    private(set) var pairedDevice: CompanionDevice?
    private(set) var noticeKey: String?
    private(set) var agent = AgentState()
    private(set) var openedTask: BlackboardTask?
    private(set) var taskDetail: TaskDetail?
    private(set) var showsDailyReport = false
    private(set) var dailyReport = DailyReportState()
    private(set) var automaticallyReconnects: Bool
    let weather = LocalWeather()
    let crossing = PhoneCrossing()
    let character: CharacterController

    @ObservationIgnored private let transport: any CompanionTransport
    @ObservationIgnored private let profileSync: ProfileSyncReceiver
    @ObservationIgnored private let store: PairingStore
    @ObservationIgnored private let preferences: ConnectionPreferences
    @ObservationIgnored private var remembered: PairingRecord?
    @ObservationIgnored private var storageLoaded = false
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var reconnectAllowed = true
    @ObservationIgnored private var retryNumber = 0
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var healthCheck: Task<Void, Never>?
    @ObservationIgnored private var handshake: CompanionHandshake?
    @ObservationIgnored private var channel: SecureChannel?
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var nextPingAt: ContinuousClock.Instant?
    @ObservationIgnored private var pongDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var requiredSequence: UInt64?
    @ObservationIgnored private var detailRequestID: String?
    @ObservationIgnored private var dailyDay: DateInterval?
    @ObservationIgnored private var dailyRequest: DailyReportQuery?
    @ObservationIgnored private var dailyRequestAt: ContinuousClock.Instant?

    convenience init() {
        self.init(transport: BLECentral(), store: PairingStore(), preferences: ConnectionPreferences())
    }

    init(transport: any CompanionTransport, store: PairingStore, preferences: ConnectionPreferences) {
        self.transport = transport
        self.store = store
        self.preferences = preferences
        let character = CharacterController()
        self.character = character
        profileSync = ProfileSyncReceiver(character: character)
        automaticallyReconnects = preferences.automaticallyReconnects
        weather.changed = { [weak self] in
            guard let self, self.crossing.enabled, self.phase == .live || self.phase == .syncing else { return }
            self.send(.ping, updateWeather: true)
        }
        crossing.send = { [weak self] command in
            guard let self else { return }
            var outgoing = command
            if command.action == .visit {
                outgoing.motion = CrossingMotion(status: self.agent.liveStatus.rawValue, action: character.action.rawValue,
                                                animationID: character.importedAnimation?.manifest.actionID)
            }
            self.send(.crossing, crossingCommand: outgoing)
        }
        transport.onEvent = { [weak self] event in self?.receive(event) }
    }

    var statusKey: String {
        switch availability {
        case .poweredOff: "connection.bluetoothOff"
        case .unauthorized: "connection.bluetoothUnauthorized"
        case .unsupported: "connection.bluetoothUnsupported"
        default: phase.titleKey
        }
    }

    var deviceName: String? { selected?.name ?? pairedDevice?.name }

    var canUseBluetooth: Bool {
        availability != .poweredOff && availability != .unauthorized && availability != .unsupported
    }

    func setForeground(_ active: Bool) {
        guard active != foreground else { return }
        foreground = active
        weather.foreground(active)
        if !active {
            resetSession()
            phase = .offline
            selected = nil
            transport.request(.idle)
            return
        }
        refreshDailyCalendar()
        guard loadPairing(), automaticallyReconnects, reconnectAllowed, let pairedDevice else { return }
        retryNumber = 0
        connect(to: pairedDevice)
    }

    func scan() {
        guard foreground, canUseBluetooth, loadPairing(), pairedDevice == nil else { return }
        resetSession()
        selected = nil
        devices = []
        noticeKey = nil
        phase = .discovering
        transport.request(.discover)
        setDeadline(.seconds(15), while: .discovering) { model in
            model.phase = .offline
            model.transport.request(.idle)
        }
    }

    func didCloseDevicePicker() {
        guard pairedDevice == nil else { return }
        resetSession()
        selected = nil
        phase = .offline
        transport.request(.idle)
    }

    func select(_ device: CompanionDevice) {
        guard foreground, canUseBluetooth, loadPairing(), pairedDevice == nil else { return }
        connect(to: device)
    }

    func reconnect() {
        guard foreground, canUseBluetooth, loadPairing(), let pairedDevice else { return }
        reconnectAllowed = true
        retryNumber = 0
        transport.request(.idle)
        connect(to: pairedDevice)
    }

    func setAutomaticallyReconnects(_ enabled: Bool) {
        automaticallyReconnects = enabled
        preferences.automaticallyReconnects = enabled
        if !enabled, phase == .retrying {
            resetSession()
            phase = .offline
        } else if enabled, foreground, phase == .offline, reconnectAllowed, let pairedDevice {
            retryNumber = 0
            connect(to: pairedDevice)
        }
    }

    func pair(using code: String) {
        guard phase == .awaitingCode else { return }
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count == 43, let key = Base64URL.decode(value), key.count == 32 else {
            noticeKey = "connection.error.invalidPairingKey"
            return
        }
        beginAuthentication(key: key, expectedDeviceID: nil)
    }

    func unpair() {
        do {
            try store.remove()
        } catch {
            noticeKey = "connection.error.clearPairing"
            return
        }
        resetSession()
        remembered = nil
        pairedDevice = nil
        selected = nil
        reconnectAllowed = true
        retryNumber = 0
        noticeKey = nil
        phase = .offline
        transport.request(.idle)
        agent = AgentState()
        closeTaskDetail()
        closeDailyReport()
        dailyReport = DailyReportState()
        character.forget()
    }

    func openTaskDetail(_ id: String) {
        guard let task = agent.snapshot?.blackboardTask(id: id) else { return }
        openedTask = task
        taskDetail = nil
        detailRequestID = UUID().uuidString
        requestTaskDetail()
    }

    func closeTaskDetail() {
        guard openedTask != nil else { return }
        openedTask = nil
        taskDetail = nil
        detailRequestID = nil
        if phase == .live { send(.getSnapshot, detailTaskID: "") }
    }

    private func requestTaskDetail() {
        guard phase == .live, let openedTask, let detailRequestID else { return }
        send(.getSnapshot, detailTaskID: openedTask.id, detailRequestID: detailRequestID)
    }

    func openDailyReport() {
        guard !showsDailyReport else { return }
        showsDailyReport = true
        refreshDailyReport(force: true)
    }

    func closeDailyReport() {
        showsDailyReport = false
        dailyReport.clearTasks()
        dailyRequest = nil
    }

    func loadMoreDailyTasks() {
        guard showsDailyReport, let after = dailyReport.next else { return }
        refreshDailyReport(force: true, after: after)
    }

    func refreshDailyCalendar() {
        refreshDailyReport()
    }

    private func refreshDailyReport(force: Bool = false, after: String? = nil) {
        let now = Date()
        let day = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: now)
        if day != dailyDay {
            dailyDay = day
            dailyReport = DailyReportState()
            dailyRequest = nil
            dailyRequestAt = nil
        }
        guard phase == .live, let day, agent.snapshot?.dailyAccess != nil,
              after == nil || after == dailyReport.next else { return }
        let tick = clock.now
        let recent = dailyRequestAt.map { $0.duration(to: tick) < .seconds(8) } ?? false
        if recent && (!force || dailyRequest?.includeTasks == true && dailyRequest?.after == after) { return }
        let query = DailyReportQuery(
            start: day.start.timeIntervalSince1970, end: day.end.timeIntervalSince1970,
            includeTasks: showsDailyReport, after: after
        )
        dailyRequest = query
        dailyRequestAt = tick
        send(.getDailyReport, daily: query)
    }

    private func loadPairing() -> Bool {
        guard !storageLoaded else { return true }
        do {
            remembered = try store.load()
            pairedDevice = remembered?.device
            storageLoaded = true
            return true
        } catch {
            noticeKey = "connection.error.readPairing"
            return false
        }
    }

    private func connect(to device: CompanionDevice) {
        resetSession()
        selected = device
        noticeKey = nil
        phase = .connecting
        transport.request(.connect(device.id))
        setDeadline(.seconds(30), while: .connecting) { model in
            model.connectionLost("connection.error.connectionTimeout", retry: true)
        }
    }

    private func beginAuthentication(key: Data, expectedDeviceID: String?) {
        do {
            let handshake = try CompanionHandshake(key: key, clientID: store.clientID(), expectedDeviceID: expectedDeviceID)
            self.handshake = handshake
            noticeKey = nil
            phase = .authenticating
            try transport.send(handshake.initialRequest())
            setDeadline(.seconds(20), while: .authenticating) { model in
                model.connectionLost("connection.error.authenticationTimeout", retry: true)
            }
        } catch is PairingStore.StorageError {
            connectionLost("connection.error.localIdentity", retry: false)
        } catch {
            connectionLost("connection.error.startAuthentication", retry: true)
        }
    }

    private func receive(_ event: TransportEvent) {
        switch event {
        case .availability(let value):
            let old = availability
            availability = value
            guard foreground else { return }
            if value == .poweredOff || value == .unauthorized || value == .unsupported || (old == .ready && value != .ready) {
                connectionLost(nil, retry: false)
            } else if value == .ready, phase == .offline, automaticallyReconnects, reconnectAllowed,
                let pairedDevice
            {
                retryNumber = 0
                connect(to: pairedDevice)
            }
        case .discovered(let device):
            guard foreground, phase == .discovering else { return }
            if let index = devices.firstIndex(where: { $0.id == device.id }) {
                devices[index] = device
            } else {
                devices.append(device)
            }
        case .ready(let id):
            guard foreground, phase == .connecting, selected?.id == id else { return }
            deadline?.cancel()
            if let remembered, remembered.device.id == id {
                beginAuthentication(key: remembered.key, expectedDeviceID: remembered.macID)
            } else {
                phase = .awaitingCode
            }
        case .received(let message):
            guard foreground else { return }
            receivePacket(message)
        case .closed(let failure):
            guard foreground, phase != .offline, phase != .retrying else { return }
            connectionLost(failure?.titleKey ?? "connection.error.disconnected", retry: true)
        }
    }

    private func receivePacket(_ data: Data) {
        guard let envelope = try? WireEnvelope.decode(data) else { return }
        if phase == .authenticating, envelope.type == "auth_challenge", channel == nil, let handshake {
            do {
                let reply = try handshake.verifyChallenge(data)
                channel = reply.channel
                try transport.send(reply.proof)
            } catch {
                reconnectAllowed = false
                connectionLost("connection.error.macVerification", retry: false)
            }
            return
        }
        if phase == .authenticating, envelope.type == "error",
            let error = try? JSONDecoder().decode(CompanionErrorMessage.self, from: data)
        {
            reconnectAllowed = false
            connectionLost(error.titleKey, retry: false)
            return
        }

        guard envelope.type == "sealed", var secure = channel,
            let plaintext = try? secure.open(data)
        else { return }
        channel = secure
        guard let inner = try? WireEnvelope.decode(plaintext) else { return }
        if phase == .authenticating {
            if inner.type == "auth_result" { finishAuthentication(plaintext, deviceID: secure.deviceID) }
            return
        }
        guard phase == .syncing || phase == .live else { return }
        switch inner.type {
        case "crossing_state":
            if let state = try? JSONDecoder().decode(CrossingState.self, from: plaintext) {
                let wasEnabled = crossing.enabled
                crossing.receive(state)
                if wasEnabled != crossing.enabled { send(.ping, updateWeather: true) }
            }
        case "profile_sync":
            if let packet = try? JSONDecoder().decode(ProfileSyncWire.Packet.self, from: plaintext) {
                profileSync.receive(packet) { [weak self] reply in
                    self?.send(.profileSyncReply, profileSyncReply: reply)
                }
            }
        case "state_snapshot":
            receiveSnapshot(plaintext, deviceID: secure.deviceID)
        case "task_detail":
            guard let message = try? AgentSnapshot.decodeMessage(TaskDetailMessage.self, from: plaintext),
                  let openedTask, message.taskId == openedTask.id, message.requestId == detailRequestID,
                  message.detail == nil || message.detail?.task.id == message.taskId else { return }
            taskDetail = message.detail
        case "daily_report":
            guard let request = dailyRequest,
                  let report = try? AgentSnapshot.decodeMessage(DailyReportMessage.self, from: plaintext),
                  report.requestId == request.requestId else { return }
            dailyRequest = nil
            var next = dailyReport
            next.apply(report, after: request.after)
            if next != dailyReport { dailyReport = next }
        case "pong":
            if phase == .live, let pong = try? JSONDecoder().decode(WirePong.self, from: plaintext) {
                receivePong(pong)
            }
        case "error":
            noticeKey = (try? JSONDecoder().decode(CompanionErrorMessage.self, from: plaintext))?.titleKey
        default:
            break
        }
    }

    private func receiveSnapshot(_ message: Data, deviceID: String) {
        let previousAccess = agent.snapshot?.dailyAccess
        guard let snapshot = try? AgentSnapshot.decode(message),
            requiredSequence.map({ snapshot.sequence >= $0 }) ?? true,
            agent.accept(snapshot, authenticatedDeviceID: deviceID)
        else { return }
        if snapshot.dailyAccess != previousAccess {
            dailyReport = DailyReportState()
            dailyRequest = nil
            dailyRequestAt = nil
        }

        postponePing()
        if phase == .syncing {
            deadline?.cancel()
            deadline = nil
            phase = .live
            retryNumber = 0
            startHealthCheck()
            requestTaskDetail()
        } else if requiredSequence != nil {
            requiredSequence = nil
            deadline?.cancel()
            deadline = nil
        }
        character.consume(snapshot)
        refreshDailyReport()
    }

    private func receivePong(_ pong: WirePong) {
        // Recovery has a separate deadline, so a healthy link cannot keep stale content live.
        postponePing()
        guard let sequence = pong.latestSequence, let current = agent.snapshot?.sequence,
            sequence > current, requiredSequence == nil
        else { return }

        requiredSequence = sequence
        agent.markStale()
        character.suspend()
        setDeadline(.seconds(12), while: .live) { model in
            model.connectionLost("connection.error.latestState", retry: true)
        }
        send(.getSnapshot)
    }

    private func finishAuthentication(_ message: Data, deviceID: String) {
        guard let handshake, let selected else { return }
        let name: String?
        do {
            name = try handshake.authenticatedName(message, deviceID: deviceID)
        } catch {
            reconnectAllowed = false
            connectionLost("connection.error.pairingConfirmation", retry: false)
            return
        }
        let device = CompanionDevice(id: selected.id, name: name ?? selected.name)
        if remembered?.device != device {
            let record = PairingRecord(device: device, macID: deviceID, key: handshake.pairingKey)
            do {
                try store.save(record)
                remembered = record
                pairedDevice = record.device
            } catch {
                guard remembered != nil else {
                    connectionLost("connection.error.savePairing", retry: false)
                    return
                }
                noticeKey = "connection.error.saveMacName"
            }
        }
        self.selected = device
        reconnectAllowed = true
        self.handshake = nil
        phase = .syncing
        // The Companion normally pushes a snapshot immediately after auth_result.
        setDeadline(.seconds(3), while: .syncing) { model in
            model.setDeadline(.seconds(12), while: .syncing) { model in
                model.connectionLost("connection.error.fullState", retry: true)
            }
            model.send(.getSnapshot)
        }
        send(.ping)
    }

    private func send(
        _ kind: WireCommand.Kind, detailTaskID: String? = nil,
        detailRequestID: String? = nil, daily: DailyReportQuery? = nil,
        updateWeather: Bool = false, crossingCommand: CrossingCommand? = nil, profileSyncReply: ProfileSyncWire.Reply? = nil
    ) {
        let isProgress = profileSyncReply?.stage == .progress
        if isProgress, !transport.canSendLowPriority { return }
        guard var secure = channel else { return }
        do {
            let packet = try secure.seal(WireCommand(
                type: kind, detailTaskId: detailTaskID, detailRequestId: detailRequestID, daily: daily,
                updateWeather: updateWeather ? true : nil,
                roomWeather: updateWeather && crossing.enabled ? weather.report : nil,
                crossingVersion: kind == .ping ? 1 : nil,
                crossingRevision: kind == .ping ? crossing.revision : nil, crossing: crossingCommand,
                profileSyncVersion: kind == .getSnapshot || kind == .ping ? ProfileSyncWire.version : nil,
                profileSyncReply: profileSyncReply
            ))
            channel = secure
            try transport.send(packet)
        } catch {
            if isProgress { return }
            connectionLost("connection.error.requestFailed", retry: true)
        }
    }

    private func startHealthCheck() {
        healthCheck?.cancel()
        healthCheck = Task { [weak self, clock] in
            while let wakeAt = self?.healthCheckDeadline, !Task.isCancelled {
                do { try await clock.sleep(until: wakeAt) } catch { return }
                guard !Task.isCancelled else { return }
                self?.checkHealth(at: clock.now)
            }
        }
    }

    private var healthCheckDeadline: ContinuousClock.Instant? { pongDeadline ?? nextPingAt }

    private func postponePing() {
        pongDeadline = nil
        nextPingAt = clock.now.advanced(by: .seconds(30))
    }

    private func checkHealth(at now: ContinuousClock.Instant) {
        guard phase == .live, let wakeAt = healthCheckDeadline, now >= wakeAt else { return }
        if pongDeadline != nil {
            connectionLost("connection.error.pingTimeout", retry: true)
        } else {
            pongDeadline = now.advanced(by: .seconds(10))
            send(.ping)
            refreshDailyReport()
        }
    }

    private func setDeadline(_ interval: Duration, while expected: ConnectionPhase, action: @escaping (ConnectionModel) -> Void) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: interval) } catch { return }
            guard let self, !Task.isCancelled, phase == expected else { return }
            action(self)
        }
    }

    private func connectionLost(_ reasonKey: String?, retry: Bool) {
        resetSession()
        transport.request(.idle)
        noticeKey = reasonKey
        guard retry, foreground, availability == .ready, automaticallyReconnects, reconnectAllowed, let pairedDevice else {
            phase = .offline
            selected = nil
            return
        }
        phase = .retrying
        let delay = min(120, 1 << retryNumber)
        retryNumber = min(7, retryNumber + 1)
        setDeadline(.seconds(delay), while: .retrying) { $0.connect(to: pairedDevice) }
    }

    private func resetSession() {
        crossing.reset()
        profileSync.reset()
        deadline?.cancel()
        deadline = nil
        healthCheck?.cancel()
        healthCheck = nil
        nextPingAt = nil
        pongDeadline = nil
        requiredSequence = nil
        dailyRequest = nil
        dailyRequestAt = nil
        handshake = nil
        channel = nil
        agent.resetConnection()
        character.suspend()
    }
}
