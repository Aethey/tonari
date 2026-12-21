import Foundation

nonisolated struct CompanionDevice: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
}

enum BluetoothAvailability: Equatable {
    case starting, ready, poweredOff, unauthorized, unsupported
}

enum TransportRequest: Equatable {
    case idle, discover
    case connect(UUID)
}

enum TransportEvent {
    case availability(BluetoothAvailability)
    case discovered(CompanionDevice)
    case ready(UUID)
    case received(Data)
    case closed(LinkFailure?)
}

enum LinkFailure: Error {
    case unavailable
    case notFound
    case incompatible
    case subscription
    case writing

    var titleKey: String {
        switch self {
        case .unavailable: "connection.error.bluetoothInterrupted"
        case .notFound: "connection.error.macNotFound"
        case .incompatible: "connection.error.incompatibleService"
        case .subscription: "connection.error.subscription"
        case .writing: "connection.error.requestFailed"
        }
    }
}

@MainActor
protocol CompanionTransport: AnyObject {
    var onEvent: ((TransportEvent) -> Void)? { get set }
    var canSendLowPriority: Bool { get }
    func request(_ request: TransportRequest)
    func send(_ message: Data) throws
}

extension CompanionTransport {
    var canSendLowPriority: Bool { true }
}
