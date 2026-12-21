import CryptoKit
import Foundation
import Security

nonisolated enum Base64URL {
    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ value: String) -> Data? {
        let padding = (4 - value.utf8.count % 4) % 4
        let base64 =
            value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: padding)
        guard let result = Data(base64Encoded: base64), encode(result) == value else { return nil }
        return result
    }
}

nonisolated enum AuthenticationError: Error {
    case randomUnavailable, invalidProof, invalidResult, invalidBox, replay, exhausted
}

nonisolated struct CompanionHandshake {
    private static let domain = "tonari-ble-v1"

    private struct Request: Encodable {
        let protocolVersion = WireProtocol.version
        let type: WireCommand.Kind
        let clientId: String
        var clientNonce: String? = nil
        var proof: String? = nil
    }

    private struct Challenge: Decodable {
        let deviceId: String
        let serverNonce: String
        let proof: String
    }

    private struct Result: Decodable {
        let deviceId: String
        let paired: Bool
        let deviceName: String?
    }

    let pairingKey: Data
    let clientID: String
    private let expectedDeviceID: String?
    private let secret: SymmetricKey
    private let clientNonce: Data

    private var mode: String { expectedDeviceID == nil ? "pair" : "resume" }

    init(key: Data, clientID: String, expectedDeviceID: String?) throws {
        guard key.count == 32 else { throw AuthenticationError.invalidProof }
        pairingKey = key
        self.clientID = clientID
        self.expectedDeviceID = expectedDeviceID
        secret = SymmetricKey(data: key)
        var nonce = [UInt8](repeating: 0, count: 16)
        let status = nonce.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, bytes.count, base)
        }
        guard status == errSecSuccess else { throw AuthenticationError.randomUnavailable }
        clientNonce = Data(nonce)
    }

    func initialRequest() throws -> Data {
        try JSONEncoder().encode(
            Request(
                type: expectedDeviceID == nil ? .pairRequest : .authenticate,
                clientId: clientID, clientNonce: Base64URL.encode(clientNonce)))
    }

    func verifyChallenge(_ message: Data) throws -> (proof: Data, channel: SecureChannel) {
        let challenge = try JSONDecoder().decode(Challenge.self, from: message)
        guard UUID(uuidString: challenge.deviceId)?.uuidString.lowercased() == challenge.deviceId,
            expectedDeviceID == nil || challenge.deviceId == expectedDeviceID,
            let nonce = Base64URL.decode(challenge.serverNonce), nonce.count == 16,
            let proof = Base64URL.decode(challenge.proof), proof.count == 32
        else {
            throw AuthenticationError.invalidProof
        }
        let fields = "\(mode)|\(challenge.deviceId)|\(clientID)|\(Base64URL.encode(clientNonce))|\(challenge.serverNonce)"
        let serverProofInput = Data("\(Self.domain)|server|\(fields)".utf8)
        guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: serverProofInput, using: secret) else {
            throw AuthenticationError.invalidProof
        }

        let clientProof = HMAC<SHA256>.authenticationCode(for: Data("\(Self.domain)|client|\(fields)".utf8), using: secret)
        let reply = try JSONEncoder().encode(
            Request(
                type: .authenticate, clientId: clientID,
                proof: Base64URL.encode(Data(clientProof))))
        let salt = clientNonce + nonce
        let context = "\(mode)|\(challenge.deviceId)|\(clientID)"
        let channel = SecureChannel(
            deviceID: challenge.deviceId,
            sendingKey: derivedKey(direction: "i2m", salt: salt, context: context),
            receivingKey: derivedKey(direction: "m2i", salt: salt, context: context))
        return (reply, channel)
    }

    func authenticatedName(_ data: Data, deviceID: String) throws -> String? {
        let result = try JSONDecoder().decode(Result.self, from: data)
        guard result.paired, result.deviceId == deviceID else { throw AuthenticationError.invalidResult }
        let name = result.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : String(name.prefix(128))
    }

    private func derivedKey(direction: String, salt: Data, context: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: secret, salt: salt,
            info: Data("\(Self.domain)|seal|\(direction)|\(context)".utf8), outputByteCount: 32)
    }
}

nonisolated struct SecureChannel {
    private struct Envelope: Codable {
        let protocolVersion: Int
        let type: String
        let counter: UInt64
        let data: String
    }

    let deviceID: String
    private let sendingKey: SymmetricKey
    private let receivingKey: SymmetricKey
    private var lastSent: UInt64 = 0
    private var lastReceived: UInt64 = 0

    init(deviceID: String, sendingKey: SymmetricKey, receivingKey: SymmetricKey) {
        self.deviceID = deviceID
        self.sendingKey = sendingKey
        self.receivingKey = receivingKey
    }

    mutating func seal(_ command: WireCommand) throws -> Data {
        guard lastSent < .max else { throw AuthenticationError.exhausted }
        let counter = lastSent + 1
        let box = try AES.GCM.seal(
            JSONEncoder().encode(command), using: sendingKey,
            nonce: nonce(counter), authenticating: aad("i2m", counter: counter))
        let data = Base64URL.encode(box.ciphertext + box.tag)
        lastSent = counter
        return try JSONEncoder().encode(
            Envelope(protocolVersion: WireProtocol.version, type: "sealed", counter: counter, data: data))
    }

    mutating func open(_ message: Data) throws -> Data {
        let envelope = try JSONDecoder().decode(Envelope.self, from: message)
        guard envelope.protocolVersion == WireProtocol.version, envelope.type == "sealed",
            let bytes = Base64URL.decode(envelope.data), bytes.count > 16
        else {
            throw AuthenticationError.invalidBox
        }
        guard envelope.counter > lastReceived else { throw AuthenticationError.replay }
        let box = try AES.GCM.SealedBox(nonce: nonce(envelope.counter), ciphertext: bytes.dropLast(16), tag: bytes.suffix(16))
        let plaintext = try AES.GCM.open(box, using: receivingKey, authenticating: aad("m2i", counter: envelope.counter))
        lastReceived = envelope.counter
        return plaintext
    }

    private func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(repeating: 0, count: 4)
        for shift in (0..<8).reversed() {
            bytes.append(UInt8(truncatingIfNeeded: counter >> (shift * 8)))
        }
        return try AES.GCM.Nonce(data: bytes)
    }

    private func aad(_ direction: String, counter: UInt64) -> Data {
        Data("tonari-ble-v1|sealed|\(direction)|\(counter)".utf8)
    }
}

nonisolated struct CompanionErrorMessage: Decodable {
    let code: String

    var titleKey: String {
        switch code {
        case "pairing_closed", "pairing_unavailable": "connection.error.pairingClosed"
        case "not_paired": "connection.error.notPaired"
        case "authentication_failed", "authentication_required": "connection.error.authenticationFailed"
        case "storage_unavailable": "connection.error.macStorage"
        case "unsupported_command": "connection.error.unsupportedCommand"
        default: "connection.error.generic"
        }
    }
}
