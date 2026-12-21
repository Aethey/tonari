import Foundation
import Observation

nonisolated struct CrossingMotion: Codable {
    let status: String
    let action: String
    let animationID: UUID?
}

nonisolated struct CrossingCommand: Codable {
    enum Action: String, Codable { case visit, recall, ack }
    let action: Action
    let revision: UInt64
    var visitID: UUID? = nil
    var motion: CrossingMotion? = nil
    var exitedRight: Bool? = nil
}

nonisolated struct CrossingState: Codable {
    let protocolVersion: Int
    let type: String
    let revision: UInt64
    let enabled: Bool
    let phoneOnLeft: Bool
    let automaticEdge: Bool?
    let onMac: Bool
    let visitID: UUID?
}

@MainActor @Observable
final class DesktopCrossing {
    private(set) var enabled: Bool
    private var phoneOnLeft: Bool
    @ObservationIgnored private var requestedSide: Bool?

    init() {
        let defaults = UserDefaults.standard
        let legacy = defaults.string(forKey: "desktopPlacement")
        enabled = defaults.object(forKey: "desktopRoomEnabled") as? Bool ?? (legacy == "left" || legacy == "right")
        phoneOnLeft = defaults.object(forKey: "desktopPhoneOnLeft") as? Bool ?? (legacy != "right")
    }

    private(set) var connected = false
    private(set) var occupied = false
    private(set) var arrival: CrossingMotion?
    @ObservationIgnored private weak var model: CompanionModel?
    @ObservationIgnored private let room = DesktopRoom()
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var visitID: UUID?
    @ObservationIgnored private var retry: Task<Void, Never>?

    func start(_ model: CompanionModel) {
        self.model = model
        model.peripheral.crossingHello = { [weak self] known in self?.hello(known) }
        model.peripheral.crossingCommand = { [weak self] command in self?.receive(command) }
        model.peripheral.crossingDisconnected = { [weak self] in self?.disconnect() }
        display()
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: "desktopRoomEnabled")
        changeOwner(visit: nil)
    }

    private func display() {
        guard let model else { return }
        room.update(model: model, enabled: enabled, phoneOnLeft: phoneOnLeft,
                    occupied: occupied, connected: connected) { [weak self] in
            guard let self, self.occupied else { return }
            self.changeOwner(visit: nil)
        }
    }

    private func hello(_ known: UInt64?) {
        if !connected {
            connected = true
            changeOwner(visit: nil)
        } else if known != revision {
            publish()
        }
    }

    private func disconnect() {
        retry?.cancel()
        retry = nil
        connected = false
        visitID = nil
        requestedSide = nil
        arrival = nil
        occupied = false
        display()
    }

    private func receive(_ command: CrossingCommand) {
        guard connected else { return }
        guard command.revision == revision else {
            if command.action != .ack { publish() }
            return
        }
        switch command.action {
        case .visit:
            guard enabled, visitID == nil, let id = command.visitID else { publish(); return }
            changeOwner(visit: id, motion: command.motion, exitedRight: command.exitedRight)
        case .recall:
            if visitID != nil { changeOwner(visit: nil) } else { publish() }
        case .ack:
            retry?.cancel()
            retry = nil
            // The phone has hidden its sprite. Only now may the desktop show it.
            if visitID != nil && !occupied {
                if let requestedSide {
                    phoneOnLeft = requestedSide
                    UserDefaults.standard.set(phoneOnLeft, forKey: "desktopPhoneOnLeft")
                    self.requestedSide = nil
                }
                occupied = true
                display()
            }
        }
    }

    private func changeOwner(visit: UUID?, motion: CrossingMotion? = nil, exitedRight: Bool? = nil) {
        retry?.cancel()
        revision += 1
        visitID = visit
        // A right-hand exit on the phone meets the left edge of the Mac.
        requestedSide = exitedRight
        arrival = motion
        occupied = false
        // Waiting for a visit ack does not change the empty room.
        if visit == nil { display() }
        guard connected else { return }
        publish()
        retry = Task { [weak self, revision] in
            for _ in 0..<2 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.revision == revision else { return }
                self.publish()
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard self?.revision == revision else { return }
            if visit != nil {
                if self?.occupied == false { self?.changeOwner(visit: nil) }
                return
            }
            // Active task snapshots can defer pings indefinitely. Repair a lost
            // return even on a busy connection, until ack or session reset.
            while !Task.isCancelled, self?.revision == revision {
                self?.publish()
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
            }
        }
    }

    private func publish() {
        model?.peripheral.sendCrossing(CrossingState(
            protocolVersion: 1, type: "crossing_state", revision: revision,
            enabled: enabled, phoneOnLeft: requestedSide ?? phoneOnLeft, automaticEdge: true,
            onMac: visitID != nil, visitID: visitID
        ))
    }
}
