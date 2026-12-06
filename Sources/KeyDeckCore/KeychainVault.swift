import Foundation
import Security

public protocol SecretVault: Sendable {
    func secret(for accountID: UUID) throws -> String?
    func allSecrets() throws -> [UUID: String]
    func setSecret(_ value: String, for accountID: UUID) throws
    func deleteSecret(for accountID: UUID) throws
}

public enum KeychainVaultError: Error, LocalizedError, Sendable {
    case osStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .osStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))"
        case .encodingFailed:
            return "Failed to encode or decode Keychain payload."
        }
    }
}

/// Stores all account API keys inside a single macOS Keychain generic-password item
/// so the user is prompted at most once instead of once per key.
public final class KeychainVault: SecretVault, Sendable {
    private let service: String
    private let account: String

    public init(service: String = "com.keydeck.vault", account: String = "api-keys-v1") {
        self.service = service
        self.account = account
    }

    public func secret(for accountID: UUID) throws -> String? {
        try allSecrets()[accountID]
    }

    public func allSecrets() throws -> [UUID: String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecItemNotFound {
            return [:]
        }
        guard status == errSecSuccess else {
            throw KeychainVaultError.osStatus(status)
        }
        guard let data = item as? Data else {
            return [:]
        }
        let rawMap = try JSONDecoder().decode([String: String].self, from: data)
        var result: [UUID: String] = [:]
        result.reserveCapacity(rawMap.count)
        for (key, value) in rawMap {
            if let uuid = UUID(uuidString: key) {
                result[uuid] = value
            }
        }
        return result
    }

    public func setSecret(_ value: String, for accountID: UUID) throws {
        var map = try allSecrets()
        map[accountID] = value
        try saveAllSecrets(map)
    }

    public func deleteSecret(for accountID: UUID) throws {
        var map = try allSecrets()
        map.removeValue(forKey: accountID)
        try saveAllSecrets(map)
    }

    private func saveAllSecrets(_ map: [UUID: String]) throws {
        let stringKeyed = Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString, $0.value) })
        let data = try JSONEncoder().encode(stringKeyed)

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let updateAttrs: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainVaultError.osStatus(addStatus)
            }
            return
        }
        throw KeychainVaultError.osStatus(updateStatus)
    }
}
