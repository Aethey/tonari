import Foundation
import Network
import Observation

@MainActor @Observable
final class StudioProfileSync {
    enum Failure: String {
        case bluetooth, bluetoothPermission, unpaired, disconnected, unsupportedPhone, preparation, localProfileLimit
        case timeout, resultUnknown, transfer, phoneBusy, integrity, phoneProfileLimit, invalidProfile, phoneStorage
        case localNetwork

        var key: String { "profileSync.failure." + rawValue }
    }

    enum Stage: Equatable {
        case idle, preparing, waitingForPhone, comparing, transferring(received: Int, total: Int), applying
        case succeeded, cancelled, failed(Failure)

        var canCancel: Bool {
            switch self {
            case .preparing, .waitingForPhone, .comparing, .transferring: true
            default: false
            }
        }

        var isActive: Bool { canCancel || self == .applying }
    }

    private struct Candidate {
        let channel: ProfileLANChannel
        let task: Task<Void, Never>
    }

    private(set) var stage = Stage.idle
    @ObservationIgnored private let peripheral: TonariPeripheral
    @ObservationIgnored private var id: UUID?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var candidates: [UUID: Candidate] = [:]
    @ObservationIgnored private var peer: UUID?
    @ObservationIgnored private var invited = false
    @ObservationIgnored private var totalMedia = 0
    @ObservationIgnored private var lastProgress = 0
    @ObservationIgnored private var sentPatch = false
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?

    init(peripheral: TonariPeripheral) {
        self.peripheral = peripheral
        peripheral.profileSyncReply = { [weak self] in self?.receive($0) }
        peripheral.profileSyncDisconnected = { [weak self] in self?.connectionLost() }
    }

    func start(prepare: @escaping @MainActor () async throws -> Payload) {
        guard !stage.isActive else { return }
        guard peripheral.status == .advertising else {
            stage = .failed(peripheral.status == .unauthorized ? .bluetoothPermission : .bluetooth)
            return
        }
        guard peripheral.pairedPhoneID != nil else { stage = .failed(.unpaired); return }
        guard peripheral.connectedPhoneID != nil else { stage = .failed(.disconnected); return }
        guard peripheral.canSyncProfile else { stage = .failed(.unsupportedPhone); return }

        let id = UUID()
        self.id = id
        stage = .preparing
        armTimeout(.seconds(120))
        preparation = Task { [weak self] in
            do {
                let payload = try await prepare()
                guard let self, !Task.isCancelled, self.id == id else { return }
                do {
                    try self.listen(id: id, key: ProfileLANWire.secret(), payload: payload)
                } catch {
                    self.finish(.failed(.localNetwork))
                }
            } catch {
                guard let self, self.id == id else { return }
                if let failure = error as? StudioBehaviorFailure, case .profileLimit = failure {
                    self.finish(.failed(.localProfileLimit))
                } else {
                    self.finish(.failed(.preparation))
                }
            }
        }
    }

    func cancel() {
        guard stage.canCancel else { return }
        abandonTransfer()
        finish(.cancelled)
    }

    private func listen(id: UUID, key: Data, payload: Payload) throws {
        let name = ProfileLANWire.serviceName(for: id)
        let listener = try NWListener(using: .tcp)
        self.listener = listener
        listener.service = NWListener.Service(name: name, type: ProfileLANWire.serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.id == id, self.peer == nil else { return }
                switch state {
                case .ready where !self.invited:
                    self.invited = self.peripheral.sendProfileSync(.init(
                        stage: .begin, id: id, serviceName: name, key: key
                    ))
                    if !self.invited {
                        self.finish(.failed(self.peripheral.connectedPhoneID == nil ? .disconnected : .transfer))
                    }
                case .failed, .cancelled:
                    self.abandonTransfer()
                    self.finish(.failed(.localNetwork))
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.id == id, self.peer == nil, self.candidates.count < 4 else {
                    connection.cancel()
                    return
                }
                self.accept(connection, session: id, key: key, payload: payload)
            }
        }
        stage = .waitingForPhone
        armTimeout(.seconds(90))
        listener.start(queue: DispatchQueue(label: "Tonari.ProfileLAN.listener"))
    }

    private func accept(_ connection: NWConnection, session: UUID, key: Data, payload: Payload) {
        let candidate = UUID()
        let channel = ProfileLANChannel(connection: connection)
        let task = Task { [weak self] in
            // Unauthenticated LAN connections must not reserve the listener indefinitely.
            let limit = Task {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                channel.cancel()
            }
            do {
                try await channel.start()
                try await channel.handshake(key: key, role: .mac)
                let baseline = try await channel.readJSON(ProfileLANWire.Baseline.self)
                limit.cancel()
                guard let self, self.id == session, self.peer == nil, !Task.isCancelled else {
                    channel.cancel()
                    return
                }
                self.peer = candidate
                self.listener?.cancel()
                self.listener = nil
                for (other, connection) in self.candidates where other != candidate {
                    connection.channel.cancel()
                    connection.task.cancel()
                }
                self.stage = .comparing
                self.armTimeout(.seconds(60))
                let patch = try payload.patch(for: baseline)
                self.totalMedia = patch.blobs.reduce(0) { $0 + $1.size }
                try await channel.sendJSON(patch)
                for blob in patch.blobs {
                    guard let data = payload.media[blob.digest] else { throw ProfileLANWire.Failure.invalid }
                    var offset = 0
                    while offset < data.count {
                        let end = min(offset + ProfileLANWire.blobChunkSize, data.count)
                        try await channel.send(data.subdata(in: offset..<end))
                        offset = end
                    }
                }
                if self.id == session { self.sentPatch = true }
            } catch {
                limit.cancel()
                channel.cancel()
                guard let self, self.id == session else { return }
                self.candidates.removeValue(forKey: candidate)
                if self.peer == candidate {
                    guard self.stage != .applying else {
                        // iPhone can finish an already staged install even if the LAN socket closes.
                        return
                    }
                    let failure: Failure
                    if error is NWError || (error as? ProfileLANWire.Failure) == .connection {
                        failure = .localNetwork
                    } else if (error as? ProfileLANWire.Failure) == .integrity {
                        failure = .integrity
                    } else {
                        failure = .transfer
                    }
                    self.abandonTransfer()
                    self.finish(.failed(failure))
                }
            }
        }
        candidates[candidate] = Candidate(channel: channel, task: task)
    }

    private func receive(_ reply: ProfileSyncWire.Reply) {
        guard reply.id == id else { return }
        switch reply.stage {
        case .ready:
            if stage == .waitingForPhone { stage = .comparing }
        case .progress:
            guard stage == .comparing || isTransferring, peer != nil,
                  let received = reply.received, let total = reply.total, total == totalMedia,
                  total > 0, (lastProgress...total).contains(received) else { return }
            lastProgress = received
            stage = .transferring(received: received, total: total)
            armTimeout(.seconds(60))
        case .applying:
            guard peer != nil, stage == .comparing || isTransferring else { return }
            stage = .applying
            armTimeout(.seconds(120))
        case .applied:
            guard peer != nil else { return }
            finish(.succeeded)
        case .failed:
            let failure: Failure
            switch reply.failure {
            case .busy: failure = .phoneBusy
            case .integrity: failure = .integrity
            case .tooLarge: failure = .phoneProfileLimit
            case .invalidProfile: failure = .invalidProfile
            case .storage: failure = .phoneStorage
            case .localNetwork: failure = .localNetwork
            case .invalidPacket, nil: failure = .transfer
            }
            finish(.failed(failure))
        }
    }

    private var isTransferring: Bool {
        if case .transferring = stage { return true }
        return false
    }

    private func armTimeout(_ duration: Duration) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self else { return }
            let failure: Failure
            if self.stage == .applying || self.sentPatch {
                failure = .resultUnknown
            } else if self.peer == nil && (self.stage == .waitingForPhone || self.stage == .comparing) {
                failure = .localNetwork
            } else {
                failure = .timeout
            }
            self.abandonTransfer()
            self.finish(.failed(failure))
        }
    }

    private func connectionLost() {
        guard stage.isActive else { return }
        finish(.failed(stage == .applying || sentPatch ? .resultUnknown : .disconnected))
    }

    private func abandonTransfer() {
        guard let id, invited, stage.canCancel else { return }
        _ = peripheral.sendProfileSync(.init(stage: .cancel, id: id))
    }

    private func finish(_ outcome: Stage) {
        id = nil
        invited = false
        peer = nil
        lastProgress = 0
        totalMedia = 0
        sentPatch = false
        listener?.cancel()
        listener = nil
        for candidate in candidates.values {
            candidate.channel.cancel()
            candidate.task.cancel()
        }
        candidates.removeAll()
        preparation?.cancel()
        preparation = nil
        watchdog?.cancel()
        watchdog = nil
        stage = outcome
    }
}
