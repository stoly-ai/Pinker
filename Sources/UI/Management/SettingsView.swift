import Observation
import SwiftUI

@MainActor
@Observable
final class SettingsModel {
    var models: ModelSettingsModel
    var sleepEnabled: Bool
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
    var runSleepNow: () async -> Void
    var loadDiagnostics: () async -> DiagnosticReport
    private let defaults: UserDefaults

    init(models: ModelSettingsModel, defaults: UserDefaults = .standard,
         petName: @escaping () -> String = { "Pinker" },
         loginEnabled: @escaping () -> Bool = { false },
         setLoginEnabled: @escaping (Bool) -> Void = { _ in },
         importPack: @escaping () -> Void = {},
         useBuiltInPack: @escaping () -> Void = {},
         runSleepNow: @escaping () async -> Void = {},
         loadDiagnostics: @escaping () async -> DiagnosticReport = { DiagnosticReport.make(
            accessibilityTrusted: false, baseURL: nil) }) {
        self.models = models
        self.defaults = defaults
        sleepEnabled = defaults.bool(forKey: ModelPreferenceKey.sleepEnabled)
        writeDailyJournal = defaults.bool(forKey: ModelPreferenceKey.sleepJournal)
        self.petName = petName
        self.loginEnabled = loginEnabled
        self.setLoginEnabled = setLoginEnabled
        self.importPack = importPack
        self.useBuiltInPack = useBuiltInPack
        self.runSleepNow = runSleepNow
        self.loadDiagnostics = loadDiagnostics
        companionPace = CompanionPace(rawValue: defaults.string(forKey: ModelPreferenceKey.companionPace) ?? "") ?? .quiet
        diagnostics = DiagnosticReport.make(
            accessibilityTrusted: false, baseURL: nil)
    }

    func setCompanionPace(_ pace: CompanionPace) {
        companionPace = pace
        defaults.set(pace.rawValue, forKey: ModelPreferenceKey.companionPace)
    }

    var onSleepEnabledChanged: (Bool) -> Void = { _ in }

    func setSleepEnabled(_ enabled: Bool) {
        guard enabled != sleepEnabled else { return }
        if enabled && !defaults.bool(forKey: ModelPreferenceKey.sleepPrivacy) {
            showPrivacyNotice = true
            return
        }
        sleepEnabled = enabled
        defaults.set(enabled, forKey: ModelPreferenceKey.sleepEnabled)
        onSleepEnabledChanged(enabled)
    }

    func acknowledgePrivacyAndEnable() {
        showPrivacyNotice = false
        defaults.set(true, forKey: ModelPreferenceKey.sleepPrivacy)
        setSleepEnabled(true)
    }

    func persistSleepOptions() {
        defaults.set(writeDailyJournal, forKey: ModelPreferenceKey.sleepJournal)
    }

    func refreshDiagnostics() async {
        diagnostics = await loadDiagnostics()
    }

    var privacyNotice: String {
        let base = "开启后，空闲时会把尚未整理的本地对话发给所选模型做摘要，并消耗相应 Token。"
        guard !sleepHint.isEmpty else { return base }
        return base + " " + sleepHint
    }
}

struct SettingsPageHeader: View {
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 21, weight: .bold, design: .rounded))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 10)
    }
}

struct SettingsToolsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(title: "情境与工具", subtitle: "宠物、开机启动与睡眠整理")
            Form {
            Section {
                LabeledContent("当前角色", value: model.petName())
                Button("导入宠物包文件夹…", action: model.importPack)
                Button("恢复默认角色（Pinker）", action: model.useBuiltInPack)
                Picker("主动冒泡", selection: Binding(get: { model.companionPace }, set: model.setCompanionPace)) {
                    ForEach(CompanionPace.allCases, id: \.self) { pace in
                        Text(pace.title).tag(pace)
                    }
                }
                Toggle("开机自启", isOn: Binding(get: { model.loginEnabled() }, set: model.setLoginEnabled))
            } header: {
                Text("宠物与开机")
            }

            Section {
                Toggle("空闲时整理记忆", isOn: Binding(get: { model.sleepEnabled }, set: model.setSleepEnabled))
                Toggle("生成桌宠每日简短日记", isOn: $model.writeDailyJournal)
                    .onChange(of: model.writeDailyJournal) { _, _ in model.persistSleepOptions() }
                Button("现在整理") { Task { await model.runSleepNow() } }
                    .disabled(!model.sleepEnabled || model.consolidating)
            } header: {
                Text("睡眠整理")
            } footer: {
                Text(model.sleepHint.isEmpty ? "空闲且插电时才会自动整理。" : model.sleepHint)
            }
        }
            .formStyle(.grouped)
            .alert("开启睡眠整理", isPresented: $model.showPrivacyNotice) {
                Button("知道了，开启") { model.acknowledgePrivacyAndEnable() }
                Button("先不开启", role: .cancel) {}
            } message: {
                Text(model.privacyNotice)
            }
        }
    }
}

struct SettingsModelView: View {
    @Bindable var model: SettingsModel
    @ObservedObject private var accessibility = AccessibilityStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(title: "模型与外观", subtitle: "聊天和睡眠整理都用下面这个云端模型")
            Form {
                Section {
                    Picker("厂商", selection: $model.models.preset) {
                        ForEach(LLMProviderPreset.allCases, id: \.self) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .onChange(of: model.models.preset) { _, preset in
                        model.models.apply(preset: preset)
                    }
                    TextField("地址", text: $model.models.baseURL)
                    TextField("模型", text: $model.models.modelName)
                    SecureField("密钥", text: $model.models.keyField)
                    HStack(spacing: 12) {
                        Button("测试连接") { Task { await model.models.testConnection() } }
                        Button("保存") { try? model.models.save() }
                        Spacer(minLength: 0)
                    }
                    if !model.models.status.isEmpty {
                        Text(model.models.status)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } header: {
                    Text("模型")
                } footer: {
                    Text("密钥只保存在本机钥匙串，不会写进聊天记录。")
                }

                Section {
                    LabeledContent("辅助功能", value: accessibility.isTrusted
                                   ? "已授权，可读取浏览器窗口标题"
                                   : "未授权时无法读取窗口标题，仍可根据前台浏览器音频识别视频")
                    LabeledContent("网络", value: model.diagnostics.network)
                    if !accessibility.isTrusted {
                        Button("开启辅助功能权限…") {
                            accessibility.requestAndOpenSettings()
                            Task { await model.refreshDiagnostics() }
                        }
                    }
                    Button("刷新诊断") {
                        accessibility.refresh()
                        Task { await model.refreshDiagnostics() }
                    }
                } header: {
                    Text("诊断")
                } footer: {
                    Text(accessibility.isTrusted
                         ? "看视频、逛网页要靠窗口标题判断，权限已开即可。"
                         : "未授权时无法读取窗口标题，仍可根据前台浏览器音频识别视频。")
                }
            }
            .formStyle(.grouped)
            .task {
                accessibility.refresh()
                await model.refreshDiagnostics()
            }
        }
    }
}
