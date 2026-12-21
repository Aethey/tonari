import Foundation
import Security

struct PairingRecord: Codable {
    let device: CompanionDevice
    let macID: String
    let key: Data
}

struct PairingStore {
    private let service = "org.example.tonariapp.companion"

    func clientID() throws -> String {
        if let bytes = try read("client-id"), let id = String(data: bytes, encoding: .utf8),
            UUID(uuidString: id)?.uuidString.lowercased() == id
        {
            return id
        }
        let id = UUID().uuidString.lowercased()
        try write(Data(id.utf8), account: "client-id")
        return id
    }

    func load() throws -> PairingRecord? {
        guard let data = try read("companion") else { return nil }
        return try JSONDecoder().decode(PairingRecord.self, from: data)
    }

    func save(_ pairing: PairingRecord) throws {
        try write(JSONEncoder().encode(pairing), account: "companion")
    }

    func remove() throws {
        let status = SecItemDelete(query(for: "companion") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.unavailable }
    }

    private func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func read(_ account: String) throws -> Data? {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError.unavailable }
        return data
    }

    private func write(_ bytes: Data, account: String) throws {
        let lookup = query(for: account)
        var item = lookup
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = bytes
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let changes = [kSecValueData as String: bytes] as CFDictionary
            guard SecItemUpdate(lookup as CFDictionary, changes) == errSecSuccess else { throw StorageError.unavailable }
        } else if status != errSecSuccess {
            throw StorageError.unavailable
        }
    }

    enum StorageError: Error { case unavailable }
}
