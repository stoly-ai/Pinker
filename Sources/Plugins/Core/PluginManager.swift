import Foundation
import Observation

@MainActor
@Observable
final class PluginManager {
    private(set) var plugins: [any PixelPetPlugin] = []
    private(set) var enabledIDs: Set<String> = []
    private(set) var hotkeys: [String: PluginHotkey] = [:]
    private(set) var hotkeyStatus: [String: String] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let hotKeyCenter: any HotKeyRegistering
    @ObservationIgnored private var hooks: PluginHostHooks
    @ObservationIgnored private var contexts: [String: PluginHostContext] = [:]
    @ObservationIgnored private var started = false

    init(
        defaults: UserDefaults = .standard,
        hotKeyCenter: any HotKeyRegistering = CarbonHotKeyCenter(),
        hooks: PluginHostHooks = PluginHostHooks()
    ) {
        self.defaults = defaults
        self.hotKeyCenter = hotKeyCenter
        self.hooks = hooks
    }

    var enabledPlugins: [any PixelPetPlugin] {
        plugins.filter { enabledIDs.contains($0.manifest.id) }
    }

    func updateHooks(_ hooks: PluginHostHooks) {
        self.hooks = hooks
        // 刷新已创建上下文并重新激活已启用插件
        let wasStarted = started
        for plugin in plugins {
            let id = plugin.manifest.id
            let ctx = PluginHostContext(pluginID: id, defaults: defaults, hooks: hooks, manager: self)
            contexts[id] = ctx
            if wasStarted && enabledIDs.contains(id) {
                plugin.deactivate()
                plugin.activate(context: ctx)
            }
        }
    }

    func register(_ plugin: any PixelPetPlugin) {
        let manifest = plugin.manifest
        guard !plugins.contains(where: { $0.manifest.id == manifest.id }) else { return }
        plugins.append(plugin)

        let enabled = loadEnabledState(for: manifest)
        if enabled {
            enabledIDs.insert(manifest.id)
        }
        if let hotkey = loadHotkey(for: manifest) {
            hotkeys[manifest.id] = hotkey
        }

        let context = PluginHostContext(pluginID: manifest.id, defaults: defaults, hooks: hooks, manager: self)
        contexts[manifest.id] = context

        if started && enabled {
            activatePlugin(plugin, context: context)
        }
    }

    func startAll() {
        guard !started else { return }
        started = true
        for plugin in plugins where enabledIDs.contains(plugin.manifest.id) {
            guard let context = contexts[plugin.manifest.id] else { continue }
            activatePlugin(plugin, context: context)
        }
    }

    func stopAll() {
        guard started else { return }
        started = false
        hotKeyCenter.unregisterAll()
        for plugin in plugins {
            plugin.deactivate()
        }
    }

    func isEnabled(_ pluginID: String) -> Bool {
        enabledIDs.contains(pluginID)
    }

    func setEnabled(_ enabled: Bool, for pluginID: String) {
        guard let plugin = plugins.first(where: { $0.manifest.id == pluginID }) else { return }
        defaults.set(enabled, forKey: enabledKey(for: pluginID))
        if enabled {
            enabledIDs.insert(pluginID)
            if started, let context = contexts[pluginID] {
                activatePlugin(plugin, context: context)
            }
        } else {
            enabledIDs.remove(pluginID)
            hotKeyCenter.unregister(pluginID: pluginID)
            hotkeyStatus.removeValue(forKey: pluginID)
            plugin.deactivate()
        }
    }

    func hotkey(for pluginID: String) -> PluginHotkey? {
        hotkeys[pluginID]
    }

    @discardableResult
    func setHotkey(_ hotkey: PluginHotkey, for pluginID: String) -> Bool {
        guard let plugin = plugins.first(where: { $0.manifest.id == pluginID }) else { return false }

        // 检查是否与其他已启用插件冲突
        if let conflict = plugins.first(where: {
            $0.manifest.id != pluginID && enabledIDs.contains($0.manifest.id) && hotkeys[$0.manifest.id] == hotkey
        }) {
            hotkeyStatus[pluginID] = "快捷键 \(hotkey.displayString) 与插件「\(conflict.manifest.name)」冲突"
            return false
        }

        hotkeys[pluginID] = hotkey
        persistHotkey(hotkey, for: pluginID)

        if started && enabledIDs.contains(pluginID) {
            return bindHotkey(hotkey, for: plugin)
        }
        hotkeyStatus.removeValue(forKey: pluginID)
        return true
    }

    func resetHotkey(for pluginID: String) {
        guard let plugin = plugins.first(where: { $0.manifest.id == pluginID }),
              let defaultHotkey = plugin.manifest.defaultHotkey else { return }
        defaults.removeObject(forKey: hotkeyKey(for: pluginID))
        _ = setHotkey(defaultHotkey, for: pluginID)
    }

    func trigger(pluginID: String) {
        guard enabledIDs.contains(pluginID),
              let plugin = plugins.first(where: { $0.manifest.id == pluginID }) else { return }
        guard !hooks.isStealthHidden(), !hooks.isSystemPaused() else { return }
        plugin.trigger()
    }

    /// 取消所有插件的进行中任务并收起浮窗/遮罩，不改变启停状态。
    func interruptAll() {
        for plugin in plugins {
            plugin.interrupt()
        }
    }

    func context(for pluginID: String) -> PluginHostContext? {
        contexts[pluginID]
    }

    // MARK: - Private

    private func activatePlugin(_ plugin: any PixelPetPlugin, context: PluginHostContext) {
        plugin.activate(context: context)
        if let hotkey = hotkeys[plugin.manifest.id] {
            _ = bindHotkey(hotkey, for: plugin)
        }
    }

    @discardableResult
    private func bindHotkey(_ hotkey: PluginHotkey, for plugin: any PixelPetPlugin) -> Bool {
        let pluginID = plugin.manifest.id
        let ok = hotKeyCenter.register(pluginID: pluginID, hotkey: hotkey) { [weak self] in
            self?.trigger(pluginID: pluginID)
        }
        if ok {
            hotkeyStatus.removeValue(forKey: pluginID)
        } else {
            hotkeyStatus[pluginID] = "快捷键 \(hotkey.displayString) 可能已被其他应用占用"
        }
        return ok
    }

    private func enabledKey(for pluginID: String) -> String {
        "PixelPet.Plugins.enabled.\(pluginID)"
    }

    private func hotkeyKey(for pluginID: String) -> String {
        "PixelPet.Plugins.hotkey.\(pluginID)"
    }

    private func loadEnabledState(for manifest: PluginManifest) -> Bool {
        let key = enabledKey(for: manifest.id)
        guard defaults.object(forKey: key) != nil else { return manifest.defaultEnabled }
        return defaults.bool(forKey: key)
    }

    private func loadHotkey(for manifest: PluginManifest) -> PluginHotkey? {
        guard let data = defaults.data(forKey: hotkeyKey(for: manifest.id)),
              let decoded = try? JSONDecoder().decode(PluginHotkey.self, from: data) else {
            return manifest.defaultHotkey
        }
        return decoded
    }

    private func persistHotkey(_ hotkey: PluginHotkey, for pluginID: String) {
        if let data = try? JSONEncoder().encode(hotkey) {
            defaults.set(data, forKey: hotkeyKey(for: pluginID))
        }
    }
}
