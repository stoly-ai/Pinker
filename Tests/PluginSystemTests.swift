import Carbon.HIToolbox
import Foundation
import XCTest
@testable import PixelPet

@MainActor
final class PluginSystemTests: XCTestCase {
    private var defaultsSuiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "PixelPet.PluginSystemTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        super.tearDown()
    }

    func testRegisterStartEnableDisableAndPersistence() {
        let hotKeys = MockHotKeyCenter()
        let manager = PluginManager(defaults: defaults, hotKeyCenter: hotKeys)
        let plugin = StubPlugin(
            id: "com.pixelpet.test.alpha",
            name: "测试插件",
            defaultEnabled: true,
            defaultHotkey: .optionS
        )

        manager.register(plugin)
        XCTAssertTrue(manager.isEnabled(plugin.manifest.id))
        XCTAssertEqual(manager.hotkey(for: plugin.manifest.id), .optionS)
        XCTAssertEqual(manager.hotkey(for: plugin.manifest.id)?.displayString, "⌥S")

        manager.startAll()
        XCTAssertEqual(plugin.activateCount, 1)
        XCTAssertEqual(hotKeys.registered[plugin.manifest.id], .optionS)

        // 禁用插件：注销快捷键并停用
        manager.setEnabled(false, for: plugin.manifest.id)
        XCTAssertFalse(manager.isEnabled(plugin.manifest.id))
        XCTAssertEqual(plugin.deactivateCount, 1)
        XCTAssertNil(hotKeys.registered[plugin.manifest.id])

        // 新建管理器实例应恢复持久化禁用状态
        let reloaded = PluginManager(defaults: defaults, hotKeyCenter: MockHotKeyCenter())
        let plugin2 = StubPlugin(
            id: "com.pixelpet.test.alpha",
            name: "测试插件",
            defaultEnabled: true,
            defaultHotkey: .optionS
        )
        reloaded.register(plugin2)
        XCTAssertFalse(reloaded.isEnabled(plugin2.manifest.id))
    }

    func testCustomHotkeyPersistenceConflictDetectionAndReset() {
        let hotKeys = MockHotKeyCenter()
        let manager = PluginManager(defaults: defaults, hotKeyCenter: hotKeys)
        let pluginA = StubPlugin(id: "com.pixelpet.test.a", name: "插件A", defaultEnabled: true, defaultHotkey: .optionS)
        let pluginB = StubPlugin(
            id: "com.pixelpet.test.b",
            name: "插件B",
            defaultEnabled: true,
            defaultHotkey: PluginHotkey(keyCode: UInt32(kVK_ANSI_T), carbonModifiers: UInt32(optionKey | shiftKey))
        )

        manager.register(pluginA)
        manager.register(pluginB)
        manager.startAll()

        // 插件 B 试图占用插件 A 的 ⌥S，应当被冲突检测拦截
        let conflicted = manager.setHotkey(.optionS, for: pluginB.manifest.id)
        XCTAssertFalse(conflicted)
        XCTAssertTrue(manager.hotkeyStatus[pluginB.manifest.id]?.contains("冲突") == true)

        // 修改插件 A 快捷键为 ⌘⇧K，应当成功并持久化
        let custom = PluginHotkey(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey | shiftKey))
        XCTAssertEqual(custom.displayString, "⇧⌘K")
        XCTAssertTrue(manager.setHotkey(custom, for: pluginA.manifest.id))
        XCTAssertEqual(hotKeys.registered[pluginA.manifest.id], custom)

        // 恢复默认快捷键 ⌥S
        manager.resetHotkey(for: pluginA.manifest.id)
        XCTAssertEqual(manager.hotkey(for: pluginA.manifest.id), .optionS)
        XCTAssertEqual(hotKeys.registered[pluginA.manifest.id], .optionS)
    }

    func testInterruptAllCancelsRunningPluginWork() {
        let manager = PluginManager(defaults: defaults, hotKeyCenter: MockHotKeyCenter())
        let plugin = StubPlugin(
            id: "com.pixelpet.test.interrupt",
            name: "中断测试",
            defaultEnabled: true,
            defaultHotkey: .optionS
        )
        manager.register(plugin)
        manager.startAll()
        manager.trigger(pluginID: plugin.manifest.id)
        XCTAssertEqual(plugin.triggerCount, 1)
        manager.interruptAll()
        XCTAssertEqual(plugin.interruptCount, 1)
        XCTAssertEqual(plugin.deactivateCount, 0)
        XCTAssertTrue(manager.isEnabled(plugin.manifest.id))
    }

    func testStealthOrPauseBlocksPluginTrigger() {
        var stealth = false
        var paused = false
        let hotKeys = MockHotKeyCenter()
        let hooks = PluginHostHooks(
            isStealthHidden: { stealth },
            isSystemPaused: { paused }
        )
        let manager = PluginManager(defaults: defaults, hotKeyCenter: hotKeys, hooks: hooks)
        let plugin = StubPlugin(id: "com.pixelpet.test.stealth", name: "隐身测试", defaultEnabled: true, defaultHotkey: .optionS)
        manager.register(plugin)
        manager.startAll()

        hotKeys.fire(pluginID: plugin.manifest.id)
        XCTAssertEqual(plugin.triggerCount, 1)

        stealth = true
        hotKeys.fire(pluginID: plugin.manifest.id)
        XCTAssertEqual(plugin.triggerCount, 1)

        stealth = false
        paused = true
        hotKeys.fire(pluginID: plugin.manifest.id)
        XCTAssertEqual(plugin.triggerCount, 1)
    }
}

@MainActor
private final class MockHotKeyCenter: HotKeyRegistering {
    var registered: [String: PluginHotkey] = [:]
    var handlers: [String: @MainActor () -> Void] = [:]

    func register(pluginID: String, hotkey: PluginHotkey, handler: @escaping @MainActor () -> Void) -> Bool {
        registered[pluginID] = hotkey
        handlers[pluginID] = handler
        return true
    }

    func unregister(pluginID: String) {
        registered.removeValue(forKey: pluginID)
        handlers.removeValue(forKey: pluginID)
    }

    func unregisterAll() {
        registered.removeAll()
        handlers.removeAll()
    }

    func fire(pluginID: String) {
        handlers[pluginID]?()
    }
}

@MainActor
private final class StubPlugin: PixelPetPlugin {
    let manifest: PluginManifest
    private(set) var isRunning = false
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0
    private(set) var triggerCount = 0
    private(set) var interruptCount = 0

    init(id: String, name: String, defaultEnabled: Bool, defaultHotkey: PluginHotkey?) {
        self.manifest = PluginManifest(
            id: id,
            name: name,
            version: "1.0.0",
            summary: "test",
            actionTitle: name,
            iconName: "star",
            defaultEnabled: defaultEnabled,
            requiredPermissions: [],
            defaultHotkey: defaultHotkey
        )
    }

    func activate(context: PluginHostContext) {
        activateCount += 1
    }

    func deactivate() {
        deactivateCount += 1
    }

    func trigger() {
        triggerCount += 1
    }

    func interrupt() {
        interruptCount += 1
    }
}
