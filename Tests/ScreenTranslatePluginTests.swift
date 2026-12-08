import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import PixelPet

@MainActor
final class ScreenTranslatePluginTests: XCTestCase {
    private var defaultsSuiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "PixelPet.ScreenTranslateTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        super.tearDown()
    }

    func testOCRTextNormalizerJoinsHyphenatedWordsAndTrimsBlanks() {
        let lines = [
            "  The quick brown fox jumps over the lazy  ",
            "",
            "computa-",
            "tionally efficient model.",
            "   ",
        ]
        let normalized = OCRTextNormalizer.normalize(lines)
        XCTAssertEqual(
            normalized,
            "The quick brown fox jumps over the lazy\ncomputationally efficient model."
        )
    }

    func testTranslationPromptRequestsPureChineseOutputWithoutTools() {
        let request = TranslationPromptBuilder.makeRequest(sourceText: "Hello world")
        XCTAssertTrue(request.tools.isEmpty)
        XCTAssertEqual(request.messages.count, 2)
        if case .system(let prompt) = request.messages[0] {
            XCTAssertTrue(prompt.contains("只输出中文译文"))
            XCTAssertTrue(prompt.contains("角色扮演"))
        } else {
            XCTFail("First message should be system prompt")
        }
        XCTAssertEqual(request.messages[1], .user("Hello world"))
    }

    func testHappyPathSelectOCRAndStreamChineseToBubble() async {
        let selection = ScreenSelectionResult(
            displayID: 1,
            displayLocalRect: CGRect(x: 100, y: 120, width: 240, height: 60),
            scaleFactor: 2.0
        )
        let selector = StubRegionSelector(result: selection)
        let ocr = StubOCR(result: .success("Hello, PixelPet!"))

        var presentedTitle: String?
        var bubbleUpdates: [(text: String, source: String?, copy: String?)] = []
        var busyHistory: [Bool] = []
        var failureCount = 0

        let hooks = PluginHostHooks(
            isStealthHidden: { false },
            isSystemPaused: { false },
            hasUsableModel: { true },
            presentBubble: { title, text, source, copy, _ in
                presentedTitle = title
                bubbleUpdates.append((text, source, copy))
            },
            updateBubble: { text, source, copy in
                bubbleUpdates.append((text, source, copy))
            },
            setPetBusy: { busyHistory.append($0) },
            triggerPetFailure: { failureCount += 1 },
            streamLLM: { _ in
                AsyncThrowingStream { continuation in
                    continuation.yield(.text("你好，"))
                    continuation.yield(.text("PixelPet！"))
                    continuation.finish()
                }
            }
        )

        let manager = PluginManager(defaults: defaults, hotKeyCenter: NoOpHotKeyCenter(), hooks: hooks)
        let plugin = ScreenTranslatePlugin(
            selector: selector,
            ocr: ocr,
            permissionCheck: { true },
            requestPermission: {}
        )
        manager.register(plugin)
        manager.startAll()

        XCTAssertEqual(plugin.manifest.defaultHotkey, .optionS)
        manager.trigger(pluginID: ScreenTranslatePlugin.pluginID)

        // 等待异步流程完成
        for _ in 0..<40 where plugin.isRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertFalse(plugin.isRunning)
        XCTAssertEqual(presentedTitle, "划区英译中")
        XCTAssertEqual(busyHistory, [true, false])
        XCTAssertEqual(failureCount, 0)
        XCTAssertEqual(bubbleUpdates.last?.text, "你好，PixelPet！")
        XCTAssertEqual(bubbleUpdates.last?.source, "Hello, PixelPet!")
        XCTAssertEqual(bubbleUpdates.last?.copy, "你好，PixelPet！")
    }

    func testPermissionDeniedShowsGuidanceAndRequestsAccess() {
        var requested = false
        var bubbleText: String?

        let hooks = PluginHostHooks(
            hasUsableModel: { true },
            presentBubble: { _, text, _, _, _ in bubbleText = text }
        )
        let manager = PluginManager(defaults: defaults, hotKeyCenter: NoOpHotKeyCenter(), hooks: hooks)
        let plugin = ScreenTranslatePlugin(
            selector: StubRegionSelector(result: nil),
            ocr: StubOCR(result: .success("")),
            permissionCheck: { false },
            requestPermission: { requested = true }
        )
        manager.register(plugin)
        manager.startAll()
        manager.trigger(pluginID: ScreenTranslatePlugin.pluginID)

        XCTAssertTrue(requested)
        XCTAssertTrue(bubbleText?.contains("屏幕录制") == true)
    }

    func testMissingModelTriggersOnboarding() {
        var onboardingOpened = false
        let hooks = PluginHostHooks(
            hasUsableModel: { false },
            requestModelOnboarding: { onboardingOpened = true }
        )
        let manager = PluginManager(defaults: defaults, hotKeyCenter: NoOpHotKeyCenter(), hooks: hooks)
        let plugin = ScreenTranslatePlugin(
            selector: StubRegionSelector(result: nil),
            ocr: StubOCR(result: .success("")),
            permissionCheck: { true },
            requestPermission: {}
        )
        manager.register(plugin)
        manager.startAll()
        manager.trigger(pluginID: ScreenTranslatePlugin.pluginID)

        XCTAssertTrue(onboardingOpened)
    }

    func testNoTextDetectedShowsFriendlyHintWithoutFailurePanic() async {
        let selection = ScreenSelectionResult(
            displayID: 1,
            displayLocalRect: CGRect(x: 10, y: 10, width: 100, height: 40),
            scaleFactor: 2.0
        )
        var lastText: String?
        var failureCount = 0

        let hooks = PluginHostHooks(
            hasUsableModel: { true },
            presentBubble: { _, text, _, _, _ in lastText = text },
            updateBubble: { text, _, _ in lastText = text },
            triggerPetFailure: { failureCount += 1 }
        )
        let manager = PluginManager(defaults: defaults, hotKeyCenter: NoOpHotKeyCenter(), hooks: hooks)
        let plugin = ScreenTranslatePlugin(
            selector: StubRegionSelector(result: selection),
            ocr: StubOCR(result: .failure(ScreenOCRError.noTextDetected)),
            permissionCheck: { true },
            requestPermission: {}
        )
        manager.register(plugin)
        manager.startAll()
        manager.trigger(pluginID: ScreenTranslatePlugin.pluginID)

        for _ in 0..<40 where plugin.isRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(lastText, ScreenOCRError.noTextDetected.localizedDescription)
        XCTAssertEqual(failureCount, 0)
    }

    func testBubbleHUDPanelPluginOutputAndSourceToggle() {
        let overlay = PetOverlayPanel(pack: nil)
        let panel = BubbleHUDPanel { _ in }
        panel.presentPluginOutput(
            above: overlay,
            title: "划区英译中",
            text: "你好世界",
            sourceText: "Hello world",
            copyText: "你好世界"
        )
        XCTAssertTrue(panel.pluginToolbarVisibleForTests)
        XCTAssertEqual(panel.displayedReplyForTests, "你好世界")

        panel.togglePluginSourceForTests()
        XCTAssertTrue(panel.displayedReplyForTests.contains("你好世界"))
        XCTAssertTrue(panel.displayedReplyForTests.contains("Hello world"))

        panel.togglePluginSourceForTests()
        XCTAssertEqual(panel.displayedReplyForTests, "你好世界")

        // 切回普通对话模式后插件工具栏应自动隐藏
        panel.present(above: overlay, preface: "普通对话")
        XCTAssertFalse(panel.pluginToolbarVisibleForTests)
        panel.dismiss()
    }
}

@MainActor
private final class NoOpHotKeyCenter: HotKeyRegistering {
    func register(pluginID: String, hotkey: PluginHotkey, handler: @escaping @MainActor () -> Void) -> Bool { true }
    func unregister(pluginID: String) {}
    func unregisterAll() {}
}

@MainActor
private final class StubRegionSelector: ScreenRegionSelecting {
    let result: ScreenSelectionResult?
    init(result: ScreenSelectionResult?) { self.result = result }
    func selectRegion() async -> ScreenSelectionResult? { result }
    func cancel() {}
}

private struct StubOCR: ScreenTextCapturing {
    let result: Result<String, Error>
    func captureAndRecognizeText(in selection: ScreenSelectionResult) async throws -> String {
        try result.get()
    }
}
