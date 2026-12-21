import Foundation

// Shared by Studio and iPhone. All of these messages travel inside the authenticated BLE channel.
nonisolated enum ProfileSyncWire {
    static let version = 2
    static let byteLimit = 64 * 1_024 * 1_024

    struct Packet: Codable, Sendable {
        enum Stage: String, Codable, Sendable { case begin, cancel }

        var protocolVersion = ProfileSyncWire.version
        var type = "profile_sync"
        let stage: Stage
        let id: UUID
        var serviceName: String?
        var key: Data?
    }

    struct Reply: Codable, Sendable {
        enum Stage: String, Codable, Sendable { case ready, progress, applying, applied, failed }
        enum Failure: String, Codable, Sendable {
            case busy, invalidPacket, integrity, tooLarge, invalidProfile, storage, localNetwork
        }

        let stage: Stage
        let id: UUID
        var received: Int?
        var total: Int?
        var failure: Failure?
    }
}
