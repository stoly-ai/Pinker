import Foundation
import Security

protocol APIKeyStoreProtocol: Sendable {
    func load() throws -> String?
    func save(_ key: String) throws
    func clear() throws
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

    func load() throws -> String? { box.value }
    func save(_ key: String) throws { box.value = key }
    func clear() throws { box.value = nil }

    private final class KeyBox: @unchecked Sendable {
        var value: String?
    }
}

enum PixelPetKeychain {
    static let service = "PixelPet.LLM"
    static let account = "default"

    static func query() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

struct KeychainGateway: Sendable {
    var read: @Sendable () throws -> Data?
    var write: @Sendable (Data) throws -> Void
    var remove: @Sendable () throws -> Void
}

struct KeychainAPIKeyStore: APIKeyStoreProtocol {
    var gateway: KeychainGateway

    static func production() -> KeychainAPIKeyStore {
        KeychainAPIKeyStore(gateway: KeychainGateway(
            read: {
                var query = PixelPetKeychain.query()
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess else { throw APIKeyStoreError.readFailed }
                return item as? Data
            },
            write: { data in
                SecItemDelete(PixelPetKeychain.query() as CFDictionary)
                var query = PixelPetKeychain.query()
                query[kSecValueData as String] = data
                query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
                    throw APIKeyStoreError.saveFailed
                }
            },
            remove: {
                SecItemDelete(PixelPetKeychain.query() as CFDictionary)
            }
        ))
    }

    func load() throws -> String? {
        guard let data = try gateway.read() else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { throw APIKeyStoreError.readFailed }
        return text
    }

    func save(_ key: String) throws {
        guard let data = key.data(using: .utf8) else { throw APIKeyStoreError.saveFailed }
        try gateway.write(data)
    }

    func clear() throws {
        try gateway.remove()
    }
}

enum APIKeyMask {
    static func mask(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4 else { return trimmed.isEmpty ? "" : "••••" }
        return "••••" + trimmed.suffix(4)
    }
}
