import Foundation
import Network

@MainActor
final class ProfileSyncReceiver {
    private let character: CharacterController
    private let clock = ContinuousClock()
    private var transferID: UUID?
    private var channel: ProfileLANChannel?
    private var worker: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var lastProgress: ContinuousClock.Instant?
    private var isApplying = false

    init(character: CharacterController) { self.character = character }

    func receive(
        _ packet: ProfileSyncWire.Packet, reply: @escaping @MainActor @Sendable (ProfileSyncWire.Reply) -> Void
    ) {
        guard packet.protocolVersion == ProfileSyncWire.version else { return }
        switch packet.stage {
        case .cancel:
            if transferID == packet.id { reset() }
        case .begin:
            begin(packet, reply: reply)
        }
    }

    func reset() {
        watchdog?.cancel()
        watchdog = nil
        worker?.cancel()
        channel?.cancel()
    }

    private func begin(
        _ packet: ProfileSyncWire.Packet, reply: @escaping @MainActor @Sendable (ProfileSyncWire.Reply) -> Void
    ) {
        let id = packet.id
        guard let name = packet.serviceName, name == ProfileLANWire.serviceName(for: id),
              let key = packet.key, key.count == 32 else {
            reply(.init(stage: .failed, id: id, failure: .invalidPacket))
            return
        }
        if transferID == id { return }
        guard transferID == nil, character.reserveProfileSync(id) else {
            reply(.init(stage: .failed, id: id, failure: .busy))
            return
        }

        let endpoint = NWEndpoint.service(name: name, type: ProfileLANWire.serviceType, domain: "local.", interface: nil)
        let channel = ProfileLANChannel(connection: NWConnection(to: endpoint, using: .tcp))
        self.channel = channel
        transferID = id
        deadline = clock.now.advanced(by: .seconds(35))
        lastProgress = nil
        isApplying = false
        worker = Task { [self] in
            defer {
                channel.cancel()
                watchdog?.cancel()
                watchdog = nil
                self.channel = nil
                transferID = nil
                worker = nil
                character.releaseProfileSync(id)
            }
            do {
                let baseline = try await character.profileBaseline(for: id)
                try Task.checkCancellation()
                try await channel.start()
                try await channel.handshake(key: key, role: .phone)
                try Task.checkCancellation()
                reply(.init(stage: .ready, id: id))
                try await character.synchronizeProfile(id: id, baseline: baseline, through: channel) { [weak self] received, total in
                    guard let self, !Task.isCancelled else { return }
                    let now = self.clock.now
                    self.deadline = now.advanced(by: .seconds(35))
                    if received == total || self.lastProgress.map({ $0.duration(to: now) >= .seconds(1) }) != false {
                        self.lastProgress = now
                        reply(.init(stage: .progress, id: id, received: received, total: total))
                    }
                } applying: { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    self.isApplying = true
                    self.deadline = self.clock.now.advanced(by: .seconds(120))
                    reply(.init(stage: .applying, id: id))
                }
                if !Task.isCancelled { reply(.init(stage: .applied, id: id)) }
            } catch {
                if !Task.isCancelled {
                    let failure = Self.failure(for: error)
                    character.profileSyncFailed(failure)
                    reply(.init(stage: .failed, id: id, failure: failure))
                }
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let deadline = self.deadline else { return }
                if self.clock.now >= deadline {
                    let failure: ProfileSyncWire.Reply.Failure = self.isApplying ? .storage : .localNetwork
                    self.character.profileSyncFailed(failure)
                    self.reset()
                    reply(.init(stage: .failed, id: id, failure: failure))
                    return
                }
            }
        }
    }

    private static func failure(for error: any Error) -> ProfileSyncWire.Reply.Failure {
        if error is NWError { return .localNetwork }
        if let wireError = error as? ProfileLANWire.Failure {
            switch wireError {
            case .connection: return .localNetwork
            case .invalid: return .invalidPacket
            case .integrity: return .integrity
            }
        }
        if error is DecodingError { return .invalidProfile }
        guard let problem = error as? CharacterProfileError else { return .storage }
        switch problem {
        case .version, .invalid, .invalidImage: return .invalidProfile
        case .tooLarge: return .tooLarge
        case .integrity: return .integrity
        case .read, .save: return .storage
        }
    }
}
