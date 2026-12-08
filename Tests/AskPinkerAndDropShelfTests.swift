import AppKit
import Foundation
import XCTest
@testable import PixelPet

@MainActor
final class AskPinkerAndDropShelfTests: XCTestCase {
    private var defaultsSuiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "PixelPet.AskPinkerDropShelfTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        super.tearDown()
    }

    func testQuickPromptGeneratorReturnsFixedThreeActions() {
        let prompts = QuickPromptGenerator.defaultPrompts(for: "Quantitative Easing")
        XCTAssertEqual(prompts.map(\.title), ["翻译", "解释", "扩展"])
    }

    func testAskPinkerPluginPresentsFixedPromptsAndStreamsAnswerOnClick() async {
        var presentedPrompts: [QuickPromptItem] = []
        var selectCallback: (@MainActor (QuickPromptItem) -> Void)?
        var lastAnswer = ""

        let hooks = PluginHostHooks(
            hasUsableModel: { true },
            presentBubble: { _, text, _, _, _ in lastAnswer = text },
            updateBubble: { text, _, _ in lastAnswer = text },
            presentSelectionPrompt: { _, _, prompts, onSelect, _, _ in
                presentedPrompts = prompts
                selectCallback = onSelect
            },
            streamLLM: { _ in
                AsyncThrowingStream { c in
                    c.yield(.text("量化宽松"))
                    c.yield(.text("是央行向市场注入流动性的政策。"))
                    c.finish()
                }
            }
        )

        let manager = PluginManager(defaults: defaults, hotKeyCenter: DummyHotKeyCenter(), hooks: hooks)
        let plugin = AskPinkerPlugin(monitor: DummySelectionMonitor(), permissionCheck: { true })
        manager.register(plugin)
        manager.startAll()

        plugin.openAskBubble(for: "Quantitative Easing")
        XCTAssertEqual(presentedPrompts.map(\.title), ["翻译", "解释", "扩展"])

        // 点击「解释」快捷按钮，验证流式回答写入气泡
        selectCallback?(presentedPrompts[1])
        for _ in 0..<30 where plugin.isRunning {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(lastAnswer, "量化宽松是央行向市场注入流动性的政策。")
    }

    func testDropShelfStoreAddDedupeRefreshAndClear() {
        var existingPaths: Set<String> = ["/tmp/a.pdf", "/tmp/b.png"]
        let store = DropShelfStore(fileExistsCheck: { existingPaths.contains($0.path) })

        let added = store.add(urls: [
            URL(fileURLWithPath: "/tmp/a.pdf"),
            URL(fileURLWithPath: "/tmp/b.png"),
            URL(fileURLWithPath: "/tmp/missing.txt"),
        ])
        XCTAssertEqual(added, 2)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.validURLs.count, 2)

        let dup = store.add(urls: [URL(fileURLWithPath: "/tmp/a.pdf")])
        XCTAssertEqual(dup, 0)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.items.first?.fileName, "a.pdf")

        existingPaths.remove("/tmp/b.png")
        store.refreshExistence()
        XCTAssertEqual(store.validURLs.count, 1)

        store.removeMissing()
        XCTAssertEqual(store.items.count, 1)

        store.clear()
        XCTAssertTrue(store.items.isEmpty)
    }

    func testBubbleHUDPanelSelectionPromptAndQuickClick() {
        let overlay = PetOverlayPanel(pack: nil)
        let panel = BubbleHUDPanel { _ in }
        var picked: QuickPromptItem?
        let prompts = QuickPromptGenerator.defaultPrompts(for: "Latency")

        panel.presentSelectionPrompt(
            above: overlay,
            title: "问问 Pinker",
            selectedText: "Latency",
            prompts: prompts,
            onSelectPrompt: { picked = $0 },
            onSubmitCustom: { _ in }
        )
        XCTAssertEqual(panel.quickPromptTitlesForTests, ["翻译", "解释", "扩展"])
        XCTAssertTrue(panel.displayedReplyForTests.contains("Latency"))

        panel.clickQuickPromptForTests(at: 0)
        XCTAssertEqual(picked?.title, "翻译")
        XCTAssertTrue(panel.quickPromptTitlesForTests.isEmpty)
        panel.dismiss()
    }
}

@MainActor
private final class DummyHotKeyCenter: HotKeyRegistering {
    func register(pluginID: String, hotkey: PluginHotkey, handler: @escaping @MainActor () -> Void) -> Bool { true }
    func unregister(pluginID: String) {}
    func unregisterAll() {}
}

@MainActor
private final class DummySelectionMonitor: TextSelectionMonitoring {
    var onSelectionDetected: ((String, NSPoint) -> Void)?
    var onSelectionCleared: (() -> Void)?
    func start() {}
    func stop() {}
    func readCurrentSelection() -> String? { nil }
}
