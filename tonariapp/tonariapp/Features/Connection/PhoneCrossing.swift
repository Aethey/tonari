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
final class PhoneCrossing {
    private(set) var enabled = false
    private(set) var phoneOnLeft = false
    private(set) var automaticEdge = false
    private(set) var pendingRight: Bool?
    private(set) var onMac = false
    private(set) var pending = false
    private(set) var revision: UInt64?
    @ObservationIgnored var send: ((CrossingCommand) -> Void)?
    @ObservationIgnored private var visitID: UUID?
    @ObservationIgnored private var timeout: Task<Void, Never>?

    func cross(exitedRight: Bool? = nil) {
        request(.visit, exitedRight: exitedRight ?? phoneOnLeft)
    }
    func recall() { request(.recall) }

    private func request(_ action: CrossingCommand.Action, exitedRight: Bool? = nil) {
        guard enabled, !pending, let revision, onMac == (action == .recall) else { return }
        visitID = action == .visit ? UUID() : nil
        pendingRight = exitedRight
        pending = true
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.pendingRight = nil
            self?.pending = false
        }
        send?(CrossingCommand(action: action, revision: revision, visitID: visitID, exitedRight: exitedRight))
    }

    func receive(_ state: CrossingState) {
        guard state.revision > 0, state.revision >= (revision ?? 0) else { return }
        if state.revision == revision {
            send?(CrossingCommand(action: .ack, revision: state.revision))
            return
        }
        // A delayed grant after a cancelled visit must never take the sprite away.
        if state.onMac && !(state.enabled && pending && !onMac && revision == state.revision - 1
            && state.visitID != nil && visitID == state.visitID) {
            send?(CrossingCommand(action: .recall, revision: state.revision))
            return
        }
        visitID = nil
        timeout?.cancel()
        pendingRight = nil
        pending = false
        revision = state.revision
        automaticEdge = state.automaticEdge == true
        enabled = state.enabled
        phoneOnLeft = state.phoneOnLeft
        onMac = state.onMac
        send?(CrossingCommand(action: .ack, revision: state.revision))
    }

    func reset() {
        visitID = nil
        timeout?.cancel()
        timeout = nil
        revision = nil
        automaticEdge = false
        enabled = false
        pendingRight = nil
        pending = false
        onMac = false
    }
}
