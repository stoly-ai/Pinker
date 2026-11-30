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
    var quietVideoCompanion: Bool
    var petName: () -> String
    var loginEnabled: () -> Bool
    var setLoginEnabled: (Bool) -> Void
    var importPack: () -> Void
    var useBuiltInPack: () -> Void
    var runSleepNow: () async -> Void
    var loadDiagnostics: () async -> DiagnosticReport
    private let defaults: UserDefaults

    init(models: ModelSettingsModel, defaults: UserDefaults = .standard,
         petName: @escaping () -> String = { "后藤一里" },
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
        if defaults.object(forKey: ModelPreferenceKey.quietVideoCompanion) == nil {
            quietVideoCompanion = true
        } else {
            quietVideoCompanion = defaults.bool(forKey: ModelPreferenceKey.quietVideoCompanion)
        }
        diagnostics = DiagnosticReport.make(
            accessibilityTrusted: false, baseURL: nil)
    }

    func setCompanionPace(_ pace: CompanionPace) {
        companionPace = pace
        defaults.set(pace.rawValue, forKey: ModelPreferenceKey.companionPace)
    }

    func setQuietVideoCompanion(_ enabled: Bool) {
        quietVideoCompanion = enabled
        defaults.set(enabled, forKey: ModelPreferenceKey.quietVideoCompanion)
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
                Button("恢复默认角色（后藤一里）", action: model.useBuiltInPack)
                Picker("主动冒泡", selection: Binding(get: { model.companionPace }, set: model.setCompanionPace)) {
                    ForEach(CompanionPace.allCases, id: \.self) { pace in
                        Text(pace.title).tag(pace)
                    }
                }
                Toggle("开机自启", isOn: Binding(get: { model.loginEnabled() }, set: model.setLoginEnabled))
                Toggle("安静陪看视频", isOn: Binding(get: { model.quietVideoCompanion }, set: model.setQuietVideoCompanion))
            } header: {
                Text("宠物与开机")
            } footer: {
                Text("开启后，陪你看片时只循环「看电视」动作，不会每隔约 8 秒站起来重播；连续看满 10 分钟会先空闲 4 分钟再回来。关闭视频页后立即退出陪看。")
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
            SettingsPageHeader(title: "模型与外观", subtitle: "聊天与整理使用同一个云端模型")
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
                SecureField("API Key", text: $model.models.keyField)
                HStack {
                    Button("测试连接") { Task { await model.models.testConnection() } }
                    Spacer()
                    Button("保存") { try? model.models.save() }
                }
            } header: {
                Text("模型")
            } footer: {
                Text(model.models.status.isEmpty ? "密钥只保存在本机钥匙串。" : model.models.status)
            }
            Section("诊断") {
                Text(accessibility.isTrusted ? "辅助功能权限：已授权（可读取浏览器窗口标题）" : "辅助功能权限：未授权（仅按应用判断）")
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
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .task {
                accessibility.refresh()
                await model.refreshDiagnostics()
            }
        }
    }
}
