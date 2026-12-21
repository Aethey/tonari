import CryptoKit
import Foundation
import Security

enum PairingSecurity {
    static let prefix = "tonari-ble-v1"

    enum Mode: String {
        case pair, resume
    }

    struct Challenge {
        let mode: Mode
        let deviceID: String
        let clientID: String
        let clientNonce: String
        let serverNonce: String
        let secret: Data
        let expires: Date
        let credentialGeneration: UUID

        func serverProof() -> String {
            let tag = HMAC<SHA256>.authenticationCode(for: proofInput(role: "server"), using: SymmetricKey(data: secret))
            return PairingSecurity.encode(Data(tag))
        }

        func verify(_ proof: String) -> Bool {
            guard let data = PairingSecurity.decode(proof, size: 32) else { return false }
            return HMAC<SHA256>.isValidAuthenticationCode(
                data, authenticating: proofInput(role: "client"), using: SymmetricKey(data: secret)
            )
        }

        private func proofInput(role: String) -> Data {
            Data("\(PairingSecurity.prefix)|\(role)|\(mode.rawValue)|\(deviceID)|\(clientID)|\(clientNonce)|\(serverNonce)".utf8)
        }
    }

    struct Channel {
        private enum Direction: String {
            case command = "i2m"
            case notify = "m2i"
            case read = "mread"

            func associatedData(counter: UInt64) -> Data {
                Data("\(PairingSecurity.prefix)|sealed|\(rawValue)|\(counter)".utf8)
            }
        }

        private struct Envelope: Codable {
            let protocolVersion: Int
            let type: String
            let counter: UInt64
            let data: String
        }

        private let commandKey: SymmetricKey
        private let notifyKey: SymmetricKey
        private let readKey: SymmetricKey
        private var commandCounter: UInt64 = 0
        private var notifyCounter: UInt64 = 0
        private var readCounter: UInt64 = 0

        init?(challenge: Challenge) {
            guard let client = PairingSecurity.decode(challenge.clientNonce, size: 16),
                  let server = PairingSecurity.decode(challenge.serverNonce, size: 16) else { return nil }
            func derive(_ direction: Direction) -> SymmetricKey {
                let info = "\(PairingSecurity.prefix)|seal|\(direction.rawValue)|\(challenge.mode.rawValue)|\(challenge.deviceID)|\(challenge.clientID)"
                return HKDF<SHA256>.deriveKey(
                    inputKeyMaterial: SymmetricKey(data: challenge.secret),
                    salt: client + server,
                    info: Data(info.utf8),
                    outputByteCount: 32
                )
            }
            commandKey = derive(.command)
            notifyKey = derive(.notify)
            readKey = derive(.read)
        }

        mutating func openCommand(_ data: Data) -> Data? {
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  envelope.protocolVersion == BLEFrame.version, envelope.type == "sealed",
                  envelope.counter > commandCounter,
                  let combined = PairingSecurity.decode(envelope.data), combined.count > 16,
                  let nonce = try? Self.nonce(envelope.counter),
                  let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: combined.dropLast(16), tag: combined.suffix(16)),
                  let plaintext = try? AES.GCM.open(
                    box, using: commandKey, authenticating: Direction.command.associatedData(counter: envelope.counter)
                  ) else { return nil }
            commandCounter = envelope.counter
            return plaintext
        }

        mutating func seal(_ plaintext: Data, forRead: Bool = false) -> Data? {
            let direction: Direction = forRead ? .read : .notify
            let previous = forRead ? readCounter : notifyCounter
            guard previous < UInt64.max else { return nil }
            let counter = previous + 1
            guard let nonce = try? Self.nonce(counter),
                  let box = try? AES.GCM.seal(
                    plaintext, using: forRead ? readKey : notifyKey, nonce: nonce,
                    authenticating: direction.associatedData(counter: counter)
                  ) else { return nil }
            if forRead { readCounter = counter } else { notifyCounter = counter }
            return try? JSONEncoder().encode(Envelope(
                protocolVersion: BLEFrame.version, type: "sealed", counter: counter,
                data: PairingSecurity.encode(box.ciphertext + box.tag)
            ))
        }

        private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
            var bigEndian = counter.bigEndian
            let data = withUnsafeBytes(of: &bigEndian) { Data(repeating: 0, count: 4) + Data($0) }
            return try AES.GCM.Nonce(data: data)
        }
    }

    static func randomBytes(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address)
        }
        guard status == errSecSuccess else { return nil }
        return Data(bytes)
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ value: String, size: Int? = nil) -> Data? {
        let base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), size == nil || size == data.count,
              encode(data) == value else { return nil }
        return data
    }
}

struct PairedPhone: Codable, Equatable {
    let clientID: String
    let secret: Data
}

enum PairingStore {
    struct KeychainError: Error {
        let status: OSStatus
    }

    private static var localQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.example.tonarimac.bluetooth",
            kSecAttrAccount as String: "paired-iphone-v1"
        ]
    }

    private static var dataProtectionQuery: [String: Any] {
        var query = localQuery
        query[kSecUseDataProtectionKeychain as String] = true
        return query
    }

    static func load() throws -> PairedPhone? {
        guard let data = try read(dataProtectionQuery, skipMissingEntitlement: true) ?? read(localQuery) else { return nil }
        let phone = try JSONDecoder().decode(PairedPhone.self, from: data)
        guard phone.secret.count == 32,
              UUID(uuidString: phone.clientID)?.uuidString.lowercased() == phone.clientID else {
            throw KeychainError(status: errSecDecode)
        }
        return phone
    }

    static func store(_ phone: PairedPhone) throws {
        let data = try JSONEncoder().encode(phone)
        var protected = dataProtectionQuery
        protected[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        protected[kSecValueData as String] = data
        var result = SecItemAdd(protected as CFDictionary, nil)
        if result == errSecMissingEntitlement {
            // Local builds can use the file-based macOS Keychain without a provisioned access group.
            var local = localQuery
            local[kSecValueData as String] = data
            result = SecItemAdd(local as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw KeychainError(status: result) }
    }

    static func remove() throws {
        let protectedResult = SecItemDelete(dataProtectionQuery as CFDictionary)
        let localResult = SecItemDelete(localQuery as CFDictionary)
        let cleared = [errSecSuccess, errSecItemNotFound]
        guard cleared.contains(protectedResult) || protectedResult == errSecMissingEntitlement else {
            throw KeychainError(status: protectedResult)
        }
        guard cleared.contains(localResult) else { throw KeychainError(status: localResult) }
    }

    private static func read(_ query: [String: Any], skipMissingEntitlement: Bool = false) throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(request as CFDictionary, &item)
        if result == errSecItemNotFound || (skipMissingEntitlement && result == errSecMissingEntitlement) { return nil }
        guard result == errSecSuccess else { throw KeychainError(status: result) }
        guard let data = item as? Data else { throw KeychainError(status: errSecDecode) }
        return data
    }
}
