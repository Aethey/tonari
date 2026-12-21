import Foundation

nonisolated enum WireProtocol {
    static let version = 1
    static let service = "A6E10000-7F31-4C21-9B62-73E01A620001"
    static let stateCharacteristic = "A6E10001-7F31-4C21-9B62-73E01A620001"
    static let commandCharacteristic = "A6E10002-7F31-4C21-9B62-73E01A620001"
}

nonisolated struct WireCommand: Encodable {
    enum Kind: String, Encodable {
        case pairRequest = "pair_request"
        case authenticate
        case getSnapshot = "get_snapshot"
        case getDailyReport = "get_daily_report"
        case crossing
        case ping
        case profileSyncReply = "profile_sync_reply"
    }

    let protocolVersion = WireProtocol.version
    let type: Kind
    var detailTaskId: String? = nil
    var detailRequestId: String? = nil
    var daily: DailyReportQuery? = nil
    var updateWeather: Bool?
    var roomWeather: WindowWeather?
    var crossingVersion: Int?
    var crossingRevision: UInt64?
    var crossing: CrossingCommand?
    var profileSyncVersion: Int? = nil
    var profileSyncReply: ProfileSyncWire.Reply? = nil
}

nonisolated struct WireEnvelope: Decodable {
    let protocolVersion: Int
    let type: String

    static func decode(_ data: Data) throws -> Self {
        guard String(data: data, encoding: .utf8) != nil else { throw WireError.invalidUTF8 }
        let envelope = try JSONDecoder().decode(Self.self, from: data)
        guard envelope.protocolVersion == WireProtocol.version ||
                (envelope.type == "profile_sync" && envelope.protocolVersion == ProfileSyncWire.version)
        else { throw WireError.unsupportedVersion }
        return envelope
    }
}

nonisolated struct WirePong: Decodable {
    let latestSequence: UInt64?
}

nonisolated enum WireError: Error {
    case invalidUTF8
    case unsupportedVersion
    case invalidFragment
    case conflictingFragment
    case messageTooLarge
}
