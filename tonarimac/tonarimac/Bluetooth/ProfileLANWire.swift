import CryptoKit
import Foundation
import Network
import Security

// Keep this file identical on Mac and iPhone.
nonisolated enum ProfileLANWire {
    static let serviceType = "_tonari-sync._tcp"
    static let blobChunkSize = 64 * 1_024
    static let jsonLimit = 2 * 1_024 * 1_024
    static let mediaLimit = 47 * 1_024 * 1_024

    struct Configuration<Binding: Codable & Sendable>: Codable, Sendable {
        let version: Int
        let characterID: String
        let bindings: [String: [Binding]]
        let usageAnimationsConfigured: Bool?
    }

    struct Baseline: Codable, Sendable {
        let configurationDigest: String?
        let configurationHeaderDigest: String?
        let bindingDigests: [String: String]?
        let actions: [ActionBaseline]
        let cachedDigests: [String]
    }

    struct ActionBaseline: Codable, Sendable {
        let id: UUID
        let name: String
        let manifestDigest: String
        let frameDigests: [String?]
    }

    struct Patch: Codable, Sendable {
        let configuration: Data?
        let bindingUpdates: [String: Data]
        let removedBindings: [String]
        let names: [Name]
        let manifests: [Manifest]
        let frames: [Frames]
        let removed: [UUID]
        let blobs: [Blob]

        var isEmpty: Bool {
            configuration == nil && bindingUpdates.isEmpty && removedBindings.isEmpty
                && names.isEmpty && manifests.isEmpty && frames.isEmpty && removed.isEmpty && blobs.isEmpty
        }
    }

    struct Name: Codable, Sendable { let id: UUID; let name: String }
    struct Manifest: Codable, Sendable { let id: UUID; let data: Data }
    struct Frames: Codable, Sendable { let id: UUID; let digests: [String] }
    struct Blob: Codable, Sendable { let digest: String; let size: Int }

    enum Failure: Error, Sendable { case connection, invalid, integrity }

    static func serviceName(for id: UUID) -> String { "Tonari-" + id.uuidString.lowercased() }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func manifestDigest<T: Encodable>(_ manifest: T) throws -> String {
        var object = try manifestObject(encode(manifest))
        object.removeValue(forKey: "name")
        return digest(try encodeManifestObject(object))
    }

    static func configHeaderDigest<Binding>(_ value: Configuration<Binding>) throws -> String {
        let header = Configuration<Binding>(
            version: value.version, characterID: value.characterID, bindings: [:],
            usageAnimationsConfigured: value.usageAnimationsConfigured
        )
        return digest(try encode(header))
    }

    private static func manifestObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.invalid
        }
        return object
    }

    private static func encodeManifestObject(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func secret() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBufferPointer { buffer in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address)
        }
        guard status == errSecSuccess else { throw Failure.connection }
        return Data(bytes)
    }
}

actor ProfileLANChannel {
    nonisolated enum Role: Sendable { case mac, phone }

    private let connection: NWConnection
    private var writeKey: SymmetricKey?
    private var readKey: SymmetricKey?
    private var writeSequence: UInt64 = 0
    private var readSequence: UInt64 = 0

    init(connection: NWConnection) {
        self.connection = connection
    }

    nonisolated func cancel() { connection.cancel() }

    func start() async throws {
        let (states, events) = AsyncStream<NWConnection.State>.makeStream(bufferingPolicy: .bufferingNewest(1))
        connection.stateUpdateHandler = { events.yield($0) }
        defer {
            connection.stateUpdateHandler = nil
            events.finish()
        }
        connection.start(queue: DispatchQueue(label: "Tonari.ProfileLAN.connection"))
        for await state in states {
            switch state {
            case .ready:
                return
            case .failed, .cancelled:
                throw ProfileLANWire.Failure.connection
            default:
                continue
            }
        }
        cancel()
        throw CancellationError()
    }

    func handshake(key: Data, role: Role) async throws {
        guard key.count == 32, writeKey == nil, readKey == nil else { throw ProfileLANWire.Failure.invalid }
        let salt: Data
        switch role {
        case .mac:
            salt = try ProfileLANWire.secret()
            try await sendBytes(salt)
        case .phone:
            salt = try await readBytes(32)
        }
        let input = SymmetricKey(data: key)
        let serve = HKDF<SHA256>.deriveKey(inputKeyMaterial: input, salt: salt,
                                          info: Data("tonari-profile-lan-v2/mac".utf8), outputByteCount: 32)
        let request = HKDF<SHA256>.deriveKey(inputKeyMaterial: input, salt: salt,
                                            info: Data("tonari-profile-lan-v2/phone".utf8), outputByteCount: 32)
        writeKey = role == .mac ? serve : request
        readKey = role == .mac ? request : serve
    }

    func sendJSON<T: Encodable & Sendable>(_ value: T) async throws {
        try await send(ProfileLANWire.encode(value))
    }

    func readJSON<T: Decodable & Sendable>(_ type: T.Type) async throws -> T {
        try JSONDecoder().decode(type, from: await read(maximum: ProfileLANWire.jsonLimit))
    }

    func send(_ data: Data) async throws {
        guard let writeKey, (1...ProfileLANWire.jsonLimit).contains(data.count) else {
            throw ProfileLANWire.Failure.invalid
        }
        let auth = Self.bigEndian(writeSequence)
        writeSequence += 1
        guard let body = try AES.GCM.seal(data, using: writeKey, authenticating: auth).combined else {
            throw ProfileLANWire.Failure.integrity
        }
        var record = Self.bigEndian(UInt32(body.count))
        record.append(body)
        try await sendBytes(record)
    }

    func read(maximum: Int) async throws -> Data {
        guard let readKey, (1...ProfileLANWire.jsonLimit).contains(maximum) else { throw ProfileLANWire.Failure.invalid }
        let header = try await readBytes(4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        let overhead = 28 // AES-GCM combined stores a 12-byte nonce and a 16-byte tag.
        guard (overhead + 1 ... maximum + overhead).contains(length) else { throw ProfileLANWire.Failure.invalid }
        let body = try await readBytes(length)
        do {
            let box = try AES.GCM.SealedBox(combined: body)
            let plaintext = try AES.GCM.open(box, using: readKey, authenticating: Self.bigEndian(readSequence))
            readSequence += 1
            return plaintext
        } catch {
            throw ProfileLANWire.Failure.integrity
        }
    }

    private func sendBytes(_ data: Data) async throws {
        try Task.checkCancellation()
        let connection = self.connection
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, any Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { result.resume(throwing: error) } else { result.resume() }
                })
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private func readBytes(_ count: Int) async throws -> Data {
        let connection = self.connection
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            let remaining = count - data.count
            let part = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (result: CheckedContinuation<Data, any Error>) in
                    connection.receive(minimumIncompleteLength: remaining, maximumLength: remaining) { received, _, _, error in
                        if let error {
                            result.resume(throwing: error)
                        } else if let received, !received.isEmpty {
                            result.resume(returning: received)
                        } else {
                            result.resume(throwing: ProfileLANWire.Failure.connection)
                        }
                    }
                }
            } onCancel: {
                connection.cancel()
            }
            data.append(part)
        }
        return data
    }

    private static func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}
