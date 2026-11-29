import Foundation
import Observation

enum ModelPreferenceKey {
    static let preset = "PixelPet.llm.preset"
    static let baseURL = "PixelPet.llm.baseURL"
    static let model = "PixelPet.llm.model"
    static let allowAppleCloud = "PixelPet.speech.allowAppleCloud"
    static let sleepEnabled = "PixelPet.sleep.enabled"
    static let sleepLocalOnly = "PixelPet.sleep.localOllamaOnly"
    static let sleepJournal = "PixelPet.sleep.dailyJournal"
    static let sleepPrivacy = "PixelPet.sleep.privacyAcknowledged"
}

enum ModelEndpointError: Error, LocalizedError {
    case invalid
    case credentials

    var errorDescription: String? {
        switch self {
        case .invalid: "模型地址无效，没有保存。"
        case .credentials: "地址里不能带账号、密码或密钥，没有保存。"
        }
    }
}

enum ModelEndpoint {
    private static let sensitiveNames: Set<String> = [
        "api_key", "key", "token", "access_token", "secret", "password",
    ]

    static func canonicalURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty else {
            throw ModelEndpointError.invalid
        }
        if components.user != nil || components.password != nil {
            throw ModelEndpointError.credentials
        }
        if let items = components.queryItems,
           items.contains(where: { sensitiveNames.contains($0.name.lowercased()) }) {
            throw ModelEndpointError.credentials
        }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        guard let url = components.url else { throw ModelEndpointError.invalid }
        return url
    }

    static func origin(from raw: String) throws -> String {
        let url = try canonicalURL(raw)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let scheme = components?.scheme ?? "https"
        let host = components?.host ?? ""
        let port = components?.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }
}

@MainActor
@Observable
final class ModelSettingsModel {
    var preset: LLMProviderPreset
    var baseURL: String
    var modelName: String
    var keyField: String
    var allowAppleCloud: Bool
    var status = ""
    private var storedKey = ""
    private var origin = ""
    private let keys: any APIKeyStoreProtocol
    private let defaults: UserDefaults
    private let transport: LLMTransport
    var onSaved: () -> Void = {}

    init(keys: any APIKeyStoreProtocol, defaults: UserDefaults = .standard, transport: LLMTransport = .urlSession()) {
        self.keys = keys
        self.defaults = defaults
        self.transport = transport
        let storedPreset = defaults.string(forKey: ModelPreferenceKey.preset)
            .flatMap(LLMProviderPreset.init(rawValue:)) ?? .openAI
        preset = storedPreset
        let rawURL = defaults.string(forKey: ModelPreferenceKey.baseURL) ?? storedPreset.baseURL.absoluteString
        let safeURL = (try? ModelEndpoint.canonicalURL(rawURL))?.absoluteString ?? storedPreset.baseURL.absoluteString
        let resolved = (try? ModelEndpoint.origin(from: safeURL)) ?? ""
        let loaded = resolved.isEmpty ? "" : ((try? keys.load(for: resolved)) ?? "")
        baseURL = safeURL
        modelName = defaults.string(forKey: ModelPreferenceKey.model) ?? storedPreset.defaultModel
        keyField = APIKeyMask.mask(loaded)
        allowAppleCloud = defaults.bool(forKey: ModelPreferenceKey.allowAppleCloud)
        storedKey = loaded
        origin = resolved
    }

    var hasUsableModel: Bool {
        if preset == .ollama { return true }
        return !storedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func apply(preset: LLMProviderPreset) {
        self.preset = preset
        baseURL = preset.baseURL.absoluteString
        modelName = preset.defaultModel
        adoptOrigin(resetField: true)
    }

    func save() throws {
        let safeURL: URL
        do {
            safeURL = try ModelEndpoint.canonicalURL(baseURL)
        } catch {
            status = (error as? LocalizedError)?.errorDescription ?? "模型地址无效，没有保存。"
            throw error
        }
        baseURL = safeURL.absoluteString
        adoptOrigin(resetField: false)
        guard !origin.isEmpty else {
            status = ModelEndpointError.invalid.errorDescription ?? "模型地址无效，没有保存。"
            throw ModelEndpointError.invalid
        }
        let typed = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = resolvedKey(typed)
        if preset.requiresAPIKey {
            if next.isEmpty {
                try keys.clear(for: origin)
            } else {
                try keys.save(next, for: origin)
            }
            storedKey = next
            keyField = APIKeyMask.mask(next)
        } else if !typed.isEmpty, typed != APIKeyMask.mask(storedKey), !typed.contains("•") {
            try keys.save(next, for: origin)
            storedKey = next
            keyField = ""
        } else {
            keyField = ""
        }
        defaults.set(preset.rawValue, forKey: ModelPreferenceKey.preset)
        defaults.set(baseURL, forKey: ModelPreferenceKey.baseURL)
        defaults.set(modelName, forKey: ModelPreferenceKey.model)
        defaults.set(allowAppleCloud, forKey: ModelPreferenceKey.allowAppleCloud)
        status = "已保存"
        onSaved()
    }

    func configuration() throws -> LLMClientConfiguration {
        let url = try ModelEndpoint.canonicalURL(baseURL)
        baseURL = url.absoluteString
        adoptOrigin(resetField: false)
        let trimmed = storedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = preset.requiresAPIKey && !trimmed.isEmpty ? trimmed : nil
        return LLMClientConfiguration(
            baseURL: url, model: modelName, apiKey: key, requiresAPIKey: preset.requiresAPIKey
        )
    }

    func testConnection() async {
        do {
            let client = LLMClient(configuration: try probeConfiguration(), transport: transport)
            try await client.testConnection()
            status = scrub("连接成功")
        } catch {
            status = scrub((error as? LocalizedError)?.errorDescription ?? "连接失败")
        }
    }

    func detectOllama() async {
        var probe = (try? configuration()) ?? LLMClientConfiguration(preset: .ollama, apiKey: nil)
        probe.apiKey = nil
        let client = LLMClient(configuration: probe, transport: transport)
        do {
            if let url = try await client.detectLocalOllama() {
                apply(preset: .ollama)
                baseURL = url.absoluteString
                adoptOrigin(resetField: true)
                status = "已发现本地 Ollama"
            } else {
                status = "没有发现本地 Ollama"
            }
        } catch {
            status = "探测本地 Ollama 失败"
        }
    }

    private func adoptOrigin(resetField: Bool) {
        let next: String
        do {
            next = try ModelEndpoint.origin(from: baseURL)
        } catch {
            origin = ""
            storedKey = ""
            if resetField || keyField.contains("•") { keyField = "" }
            return
        }
        let changed = next != origin
        guard changed || resetField else { return }
        let previous = storedKey
        origin = next
        storedKey = (try? keys.load(for: next)) ?? ""
        let previousMask = APIKeyMask.mask(previous)
        if resetField || keyField.isEmpty || keyField == previousMask || keyField.contains("•") {
            keyField = APIKeyMask.mask(storedKey)
        }
    }

    private func resolvedKey(_ typed: String) -> String {
        if typed.isEmpty || typed == APIKeyMask.mask(storedKey) || typed.contains("•") {
            return storedKey
        }
        return typed
    }

    private func probeConfiguration() throws -> LLMClientConfiguration {
        var config = try configuration()
        guard preset.requiresAPIKey else {
            config.apiKey = nil
            return config
        }
        let typed = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, typed != APIKeyMask.mask(storedKey), !typed.contains("•") {
            config.apiKey = typed
        }
        return config
    }

    private func scrub(_ message: String) -> String {
        let secrets = [storedKey, keyField].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for secret in secrets where secret.count >= 6 && !secret.contains("•") && message.contains(secret) {
            return "连接失败"
        }
        return message
    }
}
