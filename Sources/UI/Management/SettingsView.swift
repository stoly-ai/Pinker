import Observation
import SwiftUI

@MainActor
@Observable
final class SettingsModel {
    var models: ModelSettingsModel
    var sleepEnabled: Bool
    var localOllamaOnly: Bool
    var writeDailyJournal: Bool
    var showPrivacyNotice = false
    var sleepHint = ""
    var consolidating = false
    var diagnostics: DiagnosticReport
    var petName: () -> String
    var loginEnabled: () -> Bool
    var setLoginEnabled: (Bool) -> Void
    var importPack: () -> Void
    var useBuiltInPack: () -> Void
    var runSleepNow: () async -> Void
    var loadDiagnostics: () async -> DiagnosticReport
    private let defaults: UserDefaults
    private var privacyAcknowledged: Bool

    init(models: ModelSettingsModel, defaults: UserDefaults = .standard,
         petName: @escaping () -> String = { "绿围巾小狐狸" },
         loginEnabled: @escaping () -> Bool = { false },
         setLoginEnabled: @escaping (Bool) -> Void = { _ in },
         importPack: @escaping () -> Void = {},
         useBuiltInPack: @escaping () -> Void = {},
         runSleepNow: @escaping () async -> Void = {},
         loadDiagnostics: @escaping () async -> DiagnosticReport = { DiagnosticReport.make(
            microphone: .unknown, speech: .unknown, route: .blocked(.unavailable),
            accessibilityTrusted: false, hotkeys: "尚未注册", baseURL: nil) }) {
        self.models = models
        self.defaults = defaults
        sleepEnabled = defaults.bool(forKey: ModelPreferenceKey.sleepEnabled)
        localOllamaOnly = defaults.object(forKey: ModelPreferenceKey.sleepLocalOnly) as? Bool ?? true
        writeDailyJournal = defaults.bool(forKey: ModelPreferenceKey.sleepJournal)
        privacyAcknowledged = defaults.bool(forKey: ModelPreferenceKey.sleepPrivacy)
        self.petName = petName
        self.loginEnabled = loginEnabled
        self.setLoginEnabled = setLoginEnabled
        self.importPack = importPack
        self.useBuiltInPack = useBuiltInPack
        self.runSleepNow = runSleepNow
        self.loadDiagnostics = loadDiagnostics
        diagnostics = DiagnosticReport.make(
            microphone: .unknown, speech: .unknown, route: .blocked(.unavailable),
            accessibilityTrusted: false, hotkeys: "尚未检查", baseURL: nil)
    }

    func setSleepEnabled(_ enabled: Bool) {
        guard enabled != sleepEnabled else { return }
        if enabled && !privacyAcknowledged {
            showPrivacyNotice = true
            return
        }
        sleepEnabled = enabled
        defaults.set(enabled, forKey: ModelPreferenceKey.sleepEnabled)
    }

    func acknowledgePrivacyAndEnable() {
        privacyAcknowledged = true
        showPrivacyNotice = false
        defaults.set(true, forKey: ModelPreferenceKey.sleepPrivacy)
        setSleepEnabled(true)
    }

    func persistSleepOptions() {
        defaults.set(localOllamaOnly, forKey: ModelPreferenceKey.sleepLocalOnly)
        defaults.set(writeDailyJournal, forKey: ModelPreferenceKey.sleepJournal)
    }

    func refreshDiagnostics() async {
        diagnostics = await loadDiagnostics()
    }

    var privacyNotice: String {
        let base = "开启后，空闲时会把尚未整理的本地对话发给所选模型做摘要，并消耗相应 Token。可以只允许本机 Ollama，避免发到云端。"
        guard !sleepHint.isEmpty else { return base }
        return base + " " + sleepHint
    }
}

struct SettingsToolsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section("宠物与开机") {
                Text("当前角色 \(model.petName())")
                Button("导入宠物包文件夹…", action: model.importPack)
                Button("使用默认小狐狸", action: model.useBuiltInPack)
                Toggle("开机自启", isOn: Binding(get: { model.loginEnabled() }, set: model.setLoginEnabled))
            }
            Section("睡眠整理") {
                Toggle("空闲时整理记忆", isOn: Binding(get: { model.sleepEnabled }, set: model.setSleepEnabled))
                Toggle("仅用本地 Ollama 整理", isOn: $model.localOllamaOnly)
                    .onChange(of: model.localOllamaOnly) { _, _ in model.persistSleepOptions() }
                Toggle("生成桌宠每日简短日记", isOn: $model.writeDailyJournal)
                    .onChange(of: model.writeDailyJournal) { _, _ in model.persistSleepOptions() }
                Button("现在整理") { Task { await model.runSleepNow() } }
                    .disabled(!model.sleepEnabled || model.consolidating)
                Text(model.sleepHint.isEmpty ? "空闲且插电时才会自动整理。" : model.sleepHint)
                    .font(.caption)
            }
            Section("快捷键") {
                Text("文字输入 ⌃⌥K，按住说话 ⌃⌥Space。")
                Text(model.diagnostics.hotkeys)
            }
        }
        .padding(8)
        .alert("开启睡眠整理", isPresented: $model.showPrivacyNotice) {
            Button("知道了，开启") { model.acknowledgePrivacyAndEnable() }
            Button("先不开启", role: .cancel) {}
        } message: {
            Text(model.privacyNotice)
        }
    }
}

struct SettingsModelView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section("模型") {
                Picker("厂商", selection: $model.models.preset) {
                    ForEach(LLMProviderPreset.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .onChange(of: model.models.preset) { _, preset in
                    model.models.apply(preset: preset)
                }
                TextField("Base URL", text: $model.models.baseURL)
                TextField("Model", text: $model.models.modelName)
                SecureField("API Key", text: $model.models.keyField)
                HStack {
                    Button("自动探测本地 Ollama") { Task { await model.models.detectOllama() } }
                    Button("测试连接") { Task { await model.models.testConnection() } }
                    Button("保存") { try? model.models.save() }
                }
                Toggle("允许苹果在线识别（音频会发往苹果，单次约 1 分钟）", isOn: $model.models.allowAppleCloud)
                Text(model.models.status)
            }
            Section("诊断") {
                Text(model.diagnostics.microphone)
                Text(model.diagnostics.speech)
                Text(model.diagnostics.offlineModel)
                Text(model.diagnostics.accessibility)
                Text(model.diagnostics.hotkeys)
                Text(model.diagnostics.network)
                Text(model.diagnostics.voiceDownloadHint)
                Button("刷新诊断") { Task { await model.refreshDiagnostics() } }
            }
        }
            .padding(8)
        .task { await model.refreshDiagnostics() }
    }
}
