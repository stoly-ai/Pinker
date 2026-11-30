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
    var companionPace: CompanionPace
    var petName: () -> String
    var loginEnabled: () -> Bool
    var setLoginEnabled: (Bool) -> Void
    var importPack: () -> Void
    var useBuiltInPack: () -> Void
    var summonEnabled: () -> Bool
    var setSummonEnabled: (Bool) -> Void
    var runSleepNow: () async -> Void
    var loadDiagnostics: () async -> DiagnosticReport
    private let defaults: UserDefaults
    private var privacyAcknowledged: Bool

    init(models: ModelSettingsModel, defaults: UserDefaults = .standard,
         petName: @escaping () -> String = { "后藤一里" },
         loginEnabled: @escaping () -> Bool = { false },
         setLoginEnabled: @escaping (Bool) -> Void = { _ in },
         importPack: @escaping () -> Void = {},
         useBuiltInPack: @escaping () -> Void = {},
         summonEnabled: @escaping () -> Bool = { true },
         setSummonEnabled: @escaping (Bool) -> Void = { _ in },
         runSleepNow: @escaping () async -> Void = {},
         loadDiagnostics: @escaping () async -> DiagnosticReport = { DiagnosticReport.make(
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
        self.summonEnabled = summonEnabled
        self.setSummonEnabled = setSummonEnabled
        self.runSleepNow = runSleepNow
        self.loadDiagnostics = loadDiagnostics
        companionPace = CompanionPace(rawValue: defaults.string(forKey: ModelPreferenceKey.companionPace) ?? "") ?? .quiet
        diagnostics = DiagnosticReport.make(
            accessibilityTrusted: false, hotkeys: "尚未检查", baseURL: nil)
    }

    func setCompanionPace(_ pace: CompanionPace) {
        companionPace = pace
        defaults.set(pace.rawValue, forKey: ModelPreferenceKey.companionPace)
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
                Button("恢复默认角色（后藤一里）", action: model.useBuiltInPack)
                Picker("主动冒泡", selection: Binding(get: { model.companionPace }, set: model.setCompanionPace)) {
                    ForEach(CompanionPace.allCases, id: \.self) { pace in
                        Text(pace.title).tag(pace)
                    }
                }
                Toggle("双击桌面召唤", isOn: Binding(get: { model.summonEnabled() }, set: model.setSummonEnabled))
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
                Text("文字聊天 ⌃⌥K。")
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
    @ObservedObject private var accessibility = AccessibilityStatus.shared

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
                Text(model.models.status)
            }
            Section("诊断") {
                Text(model.diagnostics.accessibility)
                Text(model.diagnostics.hotkeys)
                Text(model.diagnostics.network)
                HStack {
                    if !accessibility.isTrusted {
                        Button("开启辅助功能权限…") {
                            accessibility.requestAndOpenSettings()
                            Task { await model.refreshDiagnostics() }
                        }
                    } else {
                        Button("辅助功能权限已开启") {}
                            .disabled(true)
                    }
                    Button("刷新诊断") {
                        accessibility.refresh()
                        Task { await model.refreshDiagnostics() }
                    }
                }
            }
        }
            .padding(8)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibility.refresh()
            Task { await model.refreshDiagnostics() }
        }
        .task {
            accessibility.refresh()
            await model.refreshDiagnostics()
        }
    }
}
