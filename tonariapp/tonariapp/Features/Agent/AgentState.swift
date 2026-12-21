import Foundation

nonisolated struct AgentState {
    private(set) var snapshot: AgentSnapshot?
    private(set) var isLive = false
    private var lastSequence: UInt64?

    var liveStatus: AgentStatus { isLive ? (snapshot?.agentStatus ?? .unknown) : .unknown }

    mutating func markStale() {
        isLive = false
    }

    mutating func resetConnection() {
        markStale()
        lastSequence = nil
    }

    @discardableResult
    mutating func accept(_ value: AgentSnapshot, authenticatedDeviceID: String) -> Bool {
        guard value.deviceID == authenticatedDeviceID else { return false }
        if let lastSequence, value.sequence <= lastSequence { return false }
        lastSequence = value.sequence
        snapshot = value
        isLive = true
        return true
    }
}
