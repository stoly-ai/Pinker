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
        baseURL = defaults.string(forKey: ModelPreferenceKey.baseURL) ?? storedPreset.baseURL.absoluteString
        modelName = defaults.string(forKey: ModelPreferenceKey.model) ?? storedPreset.defaultModel
        allowAppleCloud = defaults.bool(forKey: ModelPreferenceKey.allowAppleCloud)
        let loaded = (try? keys.load()) ?? ""
        storedKey = loaded
        keyField = APIKeyMask.mask(loaded)
    }

    var hasUsableModel: Bool {
        if preset == .ollama { return true }
        return !storedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func apply(preset: LLMProviderPreset) {
        self.preset = preset
        baseURL = preset.baseURL.absoluteString
        modelName = preset.defaultModel
    }

    func save() throws {
        let typed = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
        let next: String
        if typed.isEmpty || typed == APIKeyMask.mask(storedKey) {
            next = storedKey
        } else {
            next = typed
        }
        if next.isEmpty {
            try keys.clear()
        } else {
            try keys.save(next)
        }
        storedKey = next
        keyField = APIKeyMask.mask(next)
        defaults.set(preset.rawValue, forKey: ModelPreferenceKey.preset)
        defaults.set(baseURL, forKey: ModelPreferenceKey.baseURL)
        defaults.set(modelName, forKey: ModelPreferenceKey.model)
        defaults.set(allowAppleCloud, forKey: ModelPreferenceKey.allowAppleCloud)
        status = "已保存"
        onSaved()
    }

    func configuration() -> LLMClientConfiguration {
        let url = URL(string: baseURL) ?? preset.baseURL
        let key = storedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return LLMClientConfiguration(
            baseURL: url, model: modelName, apiKey: key.isEmpty ? nil : key, requiresAPIKey: preset.requiresAPIKey
        )
    }

    func testConnection() async {
        let client = LLMClient(configuration: probeConfiguration(), transport: transport)
        do {
            try await client.testConnection()
            status = scrub("连接成功")
        } catch {
            status = scrub((error as? LocalizedError)?.errorDescription ?? "连接失败")
        }
    }

    func detectOllama() async {
        let client = LLMClient(configuration: configuration(), transport: transport)
        do {
            if let url = try await client.detectLocalOllama() {
                apply(preset: .ollama)
                baseURL = url.absoluteString
                status = "已发现本地 Ollama"
            } else {
                status = "没有发现本地 Ollama"
            }
        } catch {
            status = "探测本地 Ollama 失败"
        }
    }

    private func probeConfiguration() -> LLMClientConfiguration {
        var config = configuration()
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
