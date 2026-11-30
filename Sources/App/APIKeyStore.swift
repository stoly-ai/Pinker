import Foundation
import Security

protocol APIKeyStoreProtocol: Sendable {
    func load(for origin: String) throws -> String?
    func save(_ key: String, for origin: String) throws
    func clear(for origin: String) throws
}

enum APIKeyStoreError: Error, LocalizedError {
    case saveFailed
    case readFailed

    var errorDescription: String? {
        switch self {
        case .saveFailed: "无法保存 API Key"
        case .readFailed: "无法读取已保存的 API Key"
        }
    }
}

struct InMemoryAPIKeyStore: APIKeyStoreProtocol {
    private let box = KeyBox()

    func load(for origin: String) throws -> String? { box.values[origin] }
    func save(_ key: String, for origin: String) throws { box.values[origin] = key }
    func clear(for origin: String) throws { box.values[origin] = nil }

    private final class KeyBox: @unchecked Sendable {
        var values: [String: String] = [:]
    }
}

enum PixelPetKeychain {
    static let service = "PixelPet.LLM"

    static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

enum KeychainMutation: Sendable {
    case updated
    case missing
    case rejected
}

struct KeychainGateway: Sendable {
    var read: @Sendable (String) throws -> Data?
    var update: @Sendable (String, Data) throws -> KeychainMutation
    var add: @Sendable (String, Data) throws -> Void
    var remove: @Sendable (String) throws -> Void
}

struct KeychainAPIKeyStore: APIKeyStoreProtocol {
    var gateway: KeychainGateway

    static func production() -> KeychainAPIKeyStore {
        KeychainAPIKeyStore(gateway: KeychainGateway(
            read: { account in
                var query = PixelPetKeychain.query(account: account)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess else { throw APIKeyStoreError.readFailed }
                return item as? Data
            },
            update: { account, data in
                let status = SecItemUpdate(
                    PixelPetKeychain.query(account: account) as CFDictionary,
                    [kSecValueData as String: data] as CFDictionary
                )
                if status == errSecSuccess { return .updated }
                if status == errSecItemNotFound { return .missing }
                return .rejected
            },
            add: { account, data in
                var query = PixelPetKeychain.query(account: account)
                query[kSecValueData as String] = data
                query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
                    throw APIKeyStoreError.saveFailed
                }
            },
            remove: { account in
                let status = SecItemDelete(PixelPetKeychain.query(account: account) as CFDictionary)
                if status != errSecSuccess && status != errSecItemNotFound {
                    throw APIKeyStoreError.saveFailed
                }
            }
        ))
    }

    func load(for origin: String) throws -> String? {
        guard let data = try gateway.read(origin) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { throw APIKeyStoreError.readFailed }
        return text
    }

    func save(_ key: String, for origin: String) throws {
        guard let data = key.data(using: .utf8) else { throw APIKeyStoreError.saveFailed }
        switch try gateway.update(origin, data) {
        case .updated:
            return
        case .rejected:
            throw APIKeyStoreError.saveFailed
        case .missing:
            try gateway.add(origin, data)
        }
    }

    func clear(for origin: String) throws {
        try gateway.remove(origin)
    }
}

enum APIKeyMask {
    static func mask(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4 else { return trimmed.isEmpty ? "" : "••••" }
        return "••••" + trimmed.suffix(4)
    }
}
