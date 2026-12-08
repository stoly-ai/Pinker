import Foundation

/// 宿主向单个插件暴露的受控桥接上下文，隔离宿主内部实现细节。
@MainActor
final class PluginHostContext {
    let pluginID: String
    let defaults: UserDefaults

    private let hooks: PluginHostHooks
    private weak var manager: PluginManager?

    init(pluginID: String, defaults: UserDefaults, hooks: PluginHostHooks, manager: PluginManager) {
        self.pluginID = pluginID
        self.defaults = defaults
        self.hooks = hooks
        self.manager = manager
    }

    var isStealthHidden: Bool { hooks.isStealthHidden() }
    var isSystemPaused: Bool { hooks.isSystemPaused() }
    var hasUsableModel: Bool { hooks.hasUsableModel() }

    func requestModelOnboarding() {
        hooks.requestModelOnboarding()
    }

    func presentBubble(
        title: String,
        text: String,
        sourceText: String? = nil,
        copyText: String? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        hooks.presentBubble(title, text, sourceText, copyText, onCancel)
    }

    func updateBubble(text: String, sourceText: String? = nil, copyText: String? = nil) {
        hooks.updateBubble(text, sourceText, copyText)
    }

    func presentSelectionPrompt(
        title: String,
        selectedText: String,
        prompts: [QuickPromptItem],
        onSelectPrompt: @escaping @MainActor (QuickPromptItem) -> Void,
        onSubmitCustom: @escaping @MainActor (String) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        hooks.presentSelectionPrompt(title, selectedText, prompts, onSelectPrompt, onSubmitCustom, onCancel)
    }

    func updateQuickPrompts(_ prompts: [QuickPromptItem]) {
        hooks.updateQuickPrompts(prompts)
    }

    func dismissBubble() {
        hooks.dismissBubble()
    }

    func setPetBusy(_ busy: Bool) {
        hooks.setPetBusy(busy)
    }

    func triggerPetFailure() {
        hooks.triggerPetFailure()
    }

    func setPetFileDropHandler(_ handler: (([URL]) -> Void)?) {
        hooks.setPetFileDropHandler(handler)
    }

    func petOverlayPanel() -> PetOverlayPanel? {
        hooks.petOverlayPanel()
    }

    /// 无痕调用当前云端模型（不触发记忆捕捉与历史写入）。
    func streamLLM(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        hooks.streamLLM(request)
    }

    func currentHotkey() -> PluginHotkey? {
        manager?.hotkey(for: pluginID)
    }

    @discardableResult
    func updateHotkey(_ hotkey: PluginHotkey) -> Bool {
        manager?.setHotkey(hotkey, for: pluginID) ?? false
    }

    func resetHotkeyToDefault() {
        manager?.resetHotkey(for: pluginID)
    }

    func hotkeyStatusMessage() -> String? {
        manager?.hotkeyStatus[pluginID]
    }

    // MARK: - 命名空间配置读写

    private func namespacedKey(_ key: String) -> String {
        "PixelPet.Plugin.\(pluginID).\(key)"
    }

    func bool(forKey key: String, default defaultValue: Bool = false) -> Bool {
        let full = namespacedKey(key)
        guard defaults.object(forKey: full) != nil else { return defaultValue }
        return defaults.bool(forKey: full)
    }

    func set(_ value: Bool, forKey key: String) {
        defaults.set(value, forKey: namespacedKey(key))
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: namespacedKey(key))
    }

    func set(_ value: String?, forKey key: String) {
        defaults.set(value, forKey: namespacedKey(key))
    }
}

@MainActor
struct PluginHostHooks {
    var isStealthHidden: () -> Bool = { false }
    var isSystemPaused: () -> Bool = { false }
    var hasUsableModel: () -> Bool = { false }
    var requestModelOnboarding: () -> Void = {}
    var presentBubble: (_ title: String, _ text: String, _ sourceText: String?, _ copyText: String?, _ onCancel: (() -> Void)?) -> Void = { _, _, _, _, _ in }
    var updateBubble: (_ text: String, _ sourceText: String?, _ copyText: String?) -> Void = { _, _, _ in }
    var presentSelectionPrompt: (
        _ title: String,
        _ selectedText: String,
        _ prompts: [QuickPromptItem],
        _ onSelectPrompt: @escaping @MainActor (QuickPromptItem) -> Void,
        _ onSubmitCustom: @escaping @MainActor (String) -> Void,
        _ onCancel: (() -> Void)?
    ) -> Void = { _, _, _, _, _, _ in }
    var updateQuickPrompts: (_ prompts: [QuickPromptItem]) -> Void = { _ in }
    var dismissBubble: () -> Void = {}
    var setPetBusy: (_ busy: Bool) -> Void = { _ in }
    var triggerPetFailure: () -> Void = {}
    var setPetFileDropHandler: (_ handler: (([URL]) -> Void)?) -> Void = { _ in }
    var petOverlayPanel: () -> PetOverlayPanel? = { nil }
    var streamLLM: (_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> = { _ in
        AsyncThrowingStream { $0.finish() }
    }
}
