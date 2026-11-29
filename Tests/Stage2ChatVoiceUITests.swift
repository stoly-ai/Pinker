import AppKit
import Carbon
import Foundation
import Security
import XCTest
@testable import PixelPet

final class Stage2ChatVoiceUITests: XCTestCase {
    func testSpeechRoutePrefersOfflineAndFallsBackToText() {
        let ready = SpeechRuntimeFacts(systemAtLeast26: true, microphone: .authorized, speech: .authorized,
                                        legacyOnDevice: true, nativeOfflineInstalled: true, allowAppleCloud: false)
        XCTAssertEqual(SpeechRoutePlanner.plan(ready), .ready(.nativeOffline))

        var legacy = ready
        legacy.systemAtLeast26 = false
        legacy.nativeOfflineInstalled = false
        XCTAssertEqual(SpeechRoutePlanner.plan(legacy), .ready(.legacyOnDevice))

        var cloud = legacy
        cloud.legacyOnDevice = false
        cloud.allowAppleCloud = true
        XCTAssertEqual(SpeechRoutePlanner.plan(cloud), .ready(.legacyAppleCloud))

        cloud.allowAppleCloud = false
        XCTAssertEqual(SpeechRoutePlanner.plan(cloud), .blocked(.cloudConsent))
        XCTAssertTrue(SpeechBlock.cloudConsent.message.contains("苹果"))
        XCTAssertTrue(SpeechBlock.permission.message.contains("文字"))

        var denied = ready
        denied.microphone = .denied
        XCTAssertEqual(SpeechRoutePlanner.plan(denied), .blocked(.permission))
    }

    func testCleanerStripsMarkdownCodeAndEmoji() {
        let cleaned = SpeechTextCleaner.clean("""
        # 标题
        **粗体** 和 [文档](https://example.com/secret) 里的 `代码`
        - 第一项
        1. 第二项
        ```
        let key = "sk-secret"
        ```
        结尾 🎉
        """)
        XCTAssertFalse(cleaned.contains("sk-secret"))
        XCTAssertFalse(cleaned.contains("```"))
        XCTAssertFalse(cleaned.contains("http"))
        XCTAssertFalse(cleaned.contains("🎉"))
        XCTAssertTrue(cleaned.contains("标题"))
        XCTAssertTrue(cleaned.contains("粗体"))
        XCTAssertTrue(cleaned.contains("文档"))
        XCTAssertTrue(cleaned.contains("代码"))
        XCTAssertTrue(cleaned.contains("第一项"))
        XCTAssertTrue(cleaned.contains("第二项"))
        XCTAssertTrue(cleaned.contains("结尾"))
    }

    @MainActor
    func testTTSSplitsFirstCommaThenSentenceEndsAndInterruptClearsTheQueue() async {
        let speaker = RecordingSpeaker()
        let queue = StreamingTTSQueue(speaker: speaker)
        var audible: [Bool] = []
        queue.onAudibleChange = { audible.append($0) }
        queue.consume("你好，世界，还在。下一句！")
        queue.finish()
        await queue.waitUntilIdle()
        XCTAssertEqual(speaker.spoken, ["你好，", "世界，还在。", "下一句！"])
        XCTAssertEqual(audible, [true, false])

        let held = RecordingSpeaker()
        held.hold = true
        let interrupting = StreamingTTSQueue(speaker: held)
        interrupting.consume("先说，后面这句不要读。")
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(held.spoken, ["先说，"])
        interrupting.interrupt()
        await interrupting.waitUntilIdle()
        XCTAssertEqual(held.stopCount, 1)
        XCTAssertEqual(held.spoken, ["先说，"])
    }

    @MainActor
    func testPushToTalkMutesBeforeCueKeepsPreRollAndFallsBackWithoutCapture() async {
        let order = EventLog()
        let speaker = RecordingSpeaker()
        speaker.hold = true
        let queue = StreamingTTSQueue(speaker: speaker)
        queue.consume("正在说，请打断。")
        try? await Task.sleep(for: .milliseconds(20))
        let cue = OrderCue(log: order)
        let clock = RecordingClock()
        let capture = FakeCapture()
        capture.buffers = [SpeechAudioBuffer(samples: [0.2, 0.3], sampleRate: 16_000)]
        capture.bluetooth = true
        let provider = FakeRecognizer(result: "今天喝热茶")
        let voice = VoiceChatCoordinator(provider: provider, capture: capture, clock: clock, cue: cue, tts: queue)
        var transcript = ""
        voice.onTranscript = { transcript = $0 }
        speaker.onStop = { order.events.append("mute") }
        await voice.beginTalking()
        XCTAssertEqual(Array(order.events.prefix(2)), ["mute", "cue"])
        XCTAssertEqual(clock.slept, .milliseconds(400))
        XCTAssertTrue(capture.started)
        XCTAssertTrue(voice.bluetoothHFPNotice)
        XCTAssertTrue(voice.bluetoothNotice?.contains("音质") == true)
        await voice.endTalking()
        XCTAssertEqual(transcript, "今天喝热茶")
        XCTAssertEqual(provider.sampleCount, 2)

        let blocked = FakeRecognizer(result: "不该出现")
        blocked.availability = .blocked(.permission)
        let quiet = FakeCapture()
        let fallbackVoice = VoiceChatCoordinator(
            provider: blocked, capture: quiet, clock: RecordingClock(), cue: OrderCue(log: EventLog()), tts: queue
        )
        var fallback = ""
        fallbackVoice.onFallback = { fallback = $0 }
        await fallbackVoice.beginTalking()
        XCTAssertFalse(quiet.started)
        XCTAssertTrue(fallback.contains("文字"))
        XCTAssertTrue(transcript == "今天喝热茶")
    }

    @MainActor
    func testVoiceTranscriptReachesOrchestratorAndPermissionSkipsTheModel() async throws {
        let fixture = try MemoryFixture()
        defer { fixture.close() }
        let llm = ScriptedChatModel(text: "好的")
        let orchestrator = ChatOrchestrator(llm: llm, router: IntentRouter(), memory: fixture.store)
        let speaker = RecordingSpeaker()
        let queue = StreamingTTSQueue(speaker: speaker)
        let chat = ChatTurnController(tts: queue) { text, incognito in
            orchestrator.reply(to: text, incognito: incognito)
        }
        chat.needsOnboarding = { false }
        let provider = FakeRecognizer(result: "帮我记一下门禁 9090")
        let capture = FakeCapture()
        let voice = VoiceChatCoordinator(provider: provider, capture: capture, clock: RecordingClock(),
                                         cue: OrderCue(log: EventLog()), tts: queue)
        voice.onTranscript = { chat.submit($0) }
        await voice.beginTalking()
        await voice.endTalking()
        await chat.waitUntilIdle()
        let hits = try await fixture.store.search("9090", limit: 5)
        XCTAssertFalse(hits.isEmpty)

        let denied = FakeRecognizer(result: "不要记")
        denied.availability = .blocked(.offlineModel)
        var fallback = ""
        voice.onFallback = { fallback = $0 }
        let blockedVoice = VoiceChatCoordinator(provider: denied, capture: FakeCapture(), clock: RecordingClock(),
                                                cue: OrderCue(log: EventLog()), tts: queue)
        blockedVoice.onFallback = { fallback = $0 }
        let before = llm.requests.count
        await blockedVoice.beginTalking()
        XCTAssertEqual(llm.requests.count, before)
        XCTAssertTrue(fallback.contains("文字"))
    }

    @MainActor
    func testZeroKeyOpensOnboardingAndIncognitoDoesNotPersist() async throws {
        let fixture = try MemoryFixture()
        defer { fixture.close() }
        let llm = ScriptedChatModel(text: "记下了")
        let orchestrator = ChatOrchestrator(llm: llm, router: IntentRouter(), memory: fixture.store)
        let queue = StreamingTTSQueue(speaker: RecordingSpeaker())
        let incognito = Flag()
        let chat = ChatTurnController(tts: queue) { text, isIncognito in
            orchestrator.reply(to: text, incognito: isIncognito)
        }
        var arbiter = PetStateArbiter(now: { 1_000 }, random: { 0 })
        arbiter.handle(.sideHide(edge: .left))
        chat.send = { arbiter.handle($0) }
        var asked = false
        chat.needsOnboarding = { true }
        chat.onNeedsOnboarding = { asked = true }
        chat.incognito = { incognito.value }
        chat.submit("记住我只喝热茶")
        XCTAssertTrue(asked)
        XCTAssertTrue(llm.requests.isEmpty)
        XCTAssertEqual(arbiter.state, .sideHide(.left))

        chat.needsOnboarding = { false }
        incognito.value = true
        chat.submit("记住我只喝热茶")
        await chat.waitUntilIdle()
        let hidden = try await fixture.store.search("热茶", limit: 5)
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(arbiter.state, .sideHide(.left))

        incognito.value = false
        var sawThinking = false
        var sawSpeaking = false
        chat.send = { event in
            arbiter.handle(event)
            if arbiter.state == .ai(.thinking) { sawThinking = true }
            if arbiter.state == .ai(.speaking) { sawSpeaking = true }
        }
        chat.submit("记住我只喝热茶")
        await chat.waitUntilIdle()
        let visible = try await fixture.store.search("热茶", limit: 5)
        XCTAssertFalse(visible.isEmpty)
        XCTAssertTrue(sawThinking)
        XCTAssertTrue(sawSpeaking)
        XCTAssertEqual(arbiter.state, .sideHide(.left))
        XCTAssertFalse(llm.requests.isEmpty)
    }

    @MainActor
    func testReasoningIsNotShownOrSpoken() async {
        let speaker = RecordingSpeaker()
        let queue = StreamingTTSQueue(speaker: speaker)
        let chat = ChatTurnController(tts: queue) { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield(.reasoning("不要朗读这段思考"))
                continuation.yield(.text("就说这句话。"))
                continuation.finish()
            }
        }
        chat.needsOnboarding = { false }
        var shown = ""
        chat.onVisibleText = { shown = $0 }
        chat.submit("你好")
        await chat.waitUntilIdle()
        XCTAssertEqual(shown, "就说这句话。")
        XCTAssertEqual(speaker.spoken, ["就说这句话。"])
        XCTAssertFalse(shown.contains("思考"))
    }

    @MainActor
    func testAPIKeyStaysOutOfDefaultsAndErrors() async throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let keys = InMemoryAPIKeyStore()
        let secret = "sk-supersecretvalue"
        let model = ModelSettingsModel(keys: keys, defaults: defaults, transport: LLMTransport { _ in
            throw LeakMarker(secret: secret)
        })
        model.apply(preset: .deepSeek)
        model.keyField = secret
        try model.save()
        XCTAssertEqual(try keys.load(for: "https://api.deepseek.com"), secret)
        XCTAssertEqual(model.keyField, "••••alue")
        XCTAssertFalse(model.keyField.contains("secret"))
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        let blob = stored.values.map { "\($0)" }.joined(separator: "\n")
        XCTAssertFalse(blob.contains(secret))
        XCTAssertFalse(blob.contains("sk-"))
        XCTAssertEqual(stored[ModelPreferenceKey.preset] as? String, LLMProviderPreset.deepSeek.rawValue)
        await model.testConnection()
        XCTAssertFalse(model.status.contains(secret))
        XCTAssertFalse(model.status.contains("sk-"))
        XCTAssertEqual(APIKeyStoreError.saveFailed.localizedDescription.contains(secret), false)
        let query = PixelPetKeychain.query(account: "https://api.deepseek.com")
        XCTAssertEqual(query[kSecClass as String] as? NSString, kSecClassGenericPassword as NSString)
        XCTAssertEqual(query[kSecAttrService as String] as? String, "PixelPet.LLM")
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "https://api.deepseek.com")
    }

    func testSavedKeyRoundTripUsesGenericPasswordAttributesOnlyInMemory() throws {
        let box = MemoryKeychain()
        let store = KeychainAPIKeyStore(gateway: box.gateway)
        let origin = "https://api.deepseek.com"
        try store.save("sk-memory-only", for: origin)
        XCTAssertEqual(try store.load(for: origin), "sk-memory-only")
        XCTAssertEqual(box.addAttempts, 1)
        XCTAssertEqual(box.updateAttempts, 1)
        try store.save("sk-memory-next", for: origin)
        XCTAssertEqual(box.addAttempts, 1)
        XCTAssertEqual(box.updateAttempts, 2)
        XCTAssertEqual(try store.load(for: origin), "sk-memory-next")
        box.rejectUpdate = true
        XCTAssertThrowsError(try store.save("sk-memory-lost", for: origin))
        XCTAssertEqual(try store.load(for: origin), "sk-memory-next")
        XCTAssertEqual(box.addAttempts, 1)
        try store.clear(for: origin)
        XCTAssertNil(try store.load(for: origin))
    }

    @MainActor
    func testModelProbeFindsOllamaWithoutEchoingAKey() async throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ModelSettingsModel(keys: InMemoryAPIKeyStore(), defaults: defaults, transport: LLMTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("11434") {
                return LLMTransportResponse(statusCode: 200, body: Self.bytes("{\"models\":[]}"))
            }
            return LLMTransportResponse(statusCode: 401, body: Self.bytes(""))
        })
        await model.detectOllama()
        XCTAssertEqual(model.preset, .ollama)
        XCTAssertTrue(model.baseURL.contains("127.0.0.1:11434"))
        XCTAssertTrue(model.status.contains("已发现"))
        XCTAssertTrue(model.hasUsableModel)
    }

    @MainActor
    func testMemoryBookEditsProposalsRollbackAndConfirmedClear() async throws {
        let fixture = try MemoryFixture()
        defer { fixture.close() }
        let book = MemoryBookModel(store: fixture.store, memoryDirectory: fixture.memory)
        var revealed: URL?
        book.reveal = { revealed = $0 }
        let noteID = try await fixture.store.saveNote(MemoryNote(title: "门禁", body: "门禁号码 5566", tags: ["家"]))
        book.query = "5566"
        await book.search()
        let hit = try XCTUnwrap(book.hits.first)
        XCTAssertEqual(hit.documentID, noteID)
        XCTAssertTrue(hit.relativePath.contains("notes/"))
        await book.open(hit)
        book.noteText += "\n备用"
        await book.save()
        let saved = try await fixture.store.documentMarkdown(id: noteID)
        XCTAssertTrue(saved.contains("备用"))

        await book.openCore()
        book.pinnedText = "我钉住了热茶"
        let summaryBefore = book.summaryText
        await book.save()
        let core = try await fixture.store.coreMemoryMarkdown()
        XCTAssertTrue(core.contains("我钉住了热茶"))
        XCTAssertTrue(core.contains(MarkdownMemoryStore.pinnedStart))
        XCTAssertTrue(core.contains(summaryBefore) || core.contains(MarkdownMemoryStore.summaryStart))

        let proposal = try await fixture.store.submitProposal(
            action: .delete(targetDocumentID: noteID), reason: "这条笔记可以删"
        )
        await book.reloadProposals()
        XCTAssertEqual(book.proposals.map(\.id), [proposal.id])
        await book.decide(proposal.id, .reject)
        XCTAssertTrue(book.proposals.isEmpty)
        XCTAssertEqual(book.status, "已拒绝")

        try await fixture.store.updateCoreMemorySummaryByAI("喜欢喝茶")
        let changes = try await fixture.store.recentAIChanges(limit: 1)
        let change = try XCTUnwrap(changes.first)
        try await fixture.store.updateCoreMemoryByUser(CoreMemorySections.join(pinned: "后来又改了", summary: "另一段摘要"))
        await book.rollback(change.changeID)
        XCTAssertTrue(book.status.contains("不能静默覆盖"))

        await book.confirmClearAll()
        let stillThere = try await fixture.store.search("后来又改了", limit: 5)
        XCTAssertFalse(stillThere.isEmpty)
        book.requestClear()
        XCTAssertTrue(book.status.contains("再确认"))
        await book.confirmClearAll()
        let cleared = try await fixture.store.search("后来又改了", limit: 5)
        XCTAssertTrue(cleared.isEmpty)
        await book.rebuild()
        XCTAssertEqual(book.status, "索引已重建")
        book.revealInFinder()
        XCTAssertEqual(revealed, fixture.memory)
        XCTAssertTrue(book.uninstallNote.contains("Memory"))
        XCTAssertTrue(book.uninstallNote.contains("Runtime"))
    }

    @MainActor
    func testSleepSwitchWaitsForPrivacyAndManualTriggerStaysLocal() async throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var ran = 0
        let settings = SettingsModel(models: ModelSettingsModel(keys: InMemoryAPIKeyStore(), defaults: defaults),
                                     defaults: defaults, runSleepNow: { ran += 1 })
        settings.setSleepEnabled(true)
        XCTAssertFalse(settings.sleepEnabled)
        XCTAssertTrue(settings.showPrivacyNotice)
        XCTAssertNotEqual(defaults.bool(forKey: ModelPreferenceKey.sleepEnabled), true)
        settings.acknowledgePrivacyAndEnable()
        XCTAssertTrue(settings.sleepEnabled)
        XCTAssertTrue(defaults.bool(forKey: ModelPreferenceKey.sleepPrivacy))
        settings.localOllamaOnly = true
        settings.writeDailyJournal = true
        settings.persistSleepOptions()
        XCTAssertEqual(defaults.bool(forKey: ModelPreferenceKey.sleepLocalOnly), true)
        XCTAssertEqual(defaults.bool(forKey: ModelPreferenceKey.sleepJournal), true)
        settings.runSleepNow()
        XCTAssertEqual(ran, 1)
        let report = DiagnosticReport.make(
            microphone: .authorized, speech: .denied, route: .blocked(.permission),
            accessibilityTrusted: false, hotkeys: "⌃⌥K 已被占用",
            baseURL: URL(string: "http://192.168.1.8:11434/v1")
        )
        settings.loadDiagnostics = { report }
        await settings.refreshDiagnostics()
        XCTAssertTrue(report.microphone.contains("已授权"))
        XCTAssertTrue(report.speech.contains("已拒绝"))
        XCTAssertTrue(report.network.contains("ATS"))
        XCTAssertTrue(report.voiceDownloadHint.contains("系统设置 → 辅助功能 → 朗读内容"))
        XCTAssertEqual(settings.diagnostics, report)
    }

    @MainActor
    func testManagementWindowActivatesThenReleases() {
        let activation = FakeActivation()
        let content = NSView()
        let window = ManagementWindowController(activation: activation) { content }
        window.open()
        XCTAssertEqual(activation.policies, [.regular])
        XCTAssertEqual(activation.activations, 1)
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertEqual(activation.policies, [.regular, .accessory])
        XCTAssertTrue(window.releasedContent)
    }

    @MainActor
    func testDoubleClickOpensChatAndCancelButtonTakesFirstMouse() throws {
        let panel = PetOverlayPanel()
        var clicks = 0
        panel.onDoubleClick = { clicks += 1 }
        let view = try XCTUnwrap(panel.contentView)
        let point = CGPoint(x: 40, y: 34)
        func event(_ count: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 3,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1
            ))
        }
        view.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 2.9,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1
        )))
        view.mouseUp(with: try event(2))
        XCTAssertEqual(clicks, 1)

        var cancelled = false
        let hud = BubbleHUDPanel { _ in }
        hud.onCancel = { cancelled = true }
        hud.setReply("正在说")
        let button = try XCTUnwrap(hud.contentView?.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertTrue(button.acceptsFirstMouse(for: nil))
        button.performClick(nil)
        XCTAssertTrue(cancelled)
    }

    @MainActor
    func testLaunchHotkeyConflictIsReportedWithoutThrowing() throws {
        let target = GetApplicationEventTarget()
        var blocker: EventHotKeyRef?
        XCTAssertEqual(RegisterEventHotKey(
            UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey),
            EventHotKeyID(signature: 0x53544732, id: 9), target, UInt32(kEventHotKeyExclusive), &blocker
        ), noErr)
        let registered = try XCTUnwrap(blocker)
        defer { UnregisterEventHotKey(registered) }
        let hub = HotkeyHub()
        hub.registerForLaunch()
        XCTAssertFalse(hub.registered)
        XCTAssertTrue(hub.statusText.contains("⌃⌥K"))
        hub.registerForLaunch()
        XCTAssertFalse(hub.manager.isRegistered)
    }

    @MainActor
    func testContainerIsolatesMemoryRuntimeAndStartsTheWatcher() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pixelpet-stage2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let memory = PixelPetPaths.memoryDirectory(home: home)
        let runtime = PixelPetPaths.runtimeDirectory(home: home)
        XCTAssertTrue(memory.path.contains("Application Support/PixelPet/Memory"))
        XCTAssertTrue(runtime.path.contains("Application Support/PixelPet/Runtime"))
        XCTAssertNotEqual(memory.standardizedFileURL, runtime.standardizedFileURL)
        let suite = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try AppContainer(
            memoryDirectory: memory, runtimeDirectory: runtime, keys: InMemoryAPIKeyStore(),
            defaults: defaults, startWatcher: true
        )
        container.stopWatching()
        XCTAssertEqual(container.memoryDirectory.standardizedFileURL, memory.standardizedFileURL)
        XCTAssertEqual(container.runtimeDirectory.standardizedFileURL, runtime.standardizedFileURL)
    }

    @MainActor
    func testReleasedKeyDoesNotStartADelayedCapture() async {
        let capture = DelayedCapture()
        let voice = VoiceChatCoordinator(
            provider: FakeRecognizer(result: "不该送出"), capture: capture, clock: RecordingClock(),
            cue: OrderCue(log: EventLog()), tts: StreamingTTSQueue(speaker: RecordingSpeaker())
        )
        var transcript = ""
        voice.onTranscript = { transcript = $0 }
        let begin = Task { await voice.beginTalking() }
        while !capture.entered { await Task.yield() }
        await voice.endTalking()
        capture.release()
        await begin.value
        XCTAssertEqual(capture.startCalls, 1)
        XCTAssertFalse(capture.running)
        XCTAssertTrue(transcript.isEmpty)
    }

    @MainActor
    func testCancelledReplyLeavesThinkingAndAcceptsTapAndDrag() async {
        let chat = ChatTurnController(tts: StreamingTTSQueue(speaker: RecordingSpeaker())) { _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: CancellationError())
            }
        }
        chat.needsOnboarding = { false }
        var arbiter = PetStateArbiter(now: { 1_000 }, random: { 0 })
        arbiter.handle(.sideHide(edge: .left))
        chat.send = { arbiter.handle($0) }
        chat.submit("你好")
        await chat.waitUntilIdle()
        XCTAssertEqual(arbiter.state, .sideHide(.left))
        arbiter.handle(.tapped)
        XCTAssertEqual(arbiter.state, .reaction(.returned))
        arbiter.handle(.dragBegan)
        XCTAssertEqual(arbiter.state, .dragging)
    }

    @MainActor
    func testSwitchingHostDropsTheOldKeyAndRejectsCredentialURLs() async throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let keys = InMemoryAPIKeyStore()
        let model = ModelSettingsModel(keys: keys, defaults: defaults, transport: LLMTransport { _ in
            LLMTransportResponse(statusCode: 200, body: Self.bytes(""))
        })
        model.apply(preset: .openAI)
        model.keyField = "sk-openai-secret"
        try model.save()
        model.baseURL = "https://api.deepseek.com/v1"
        let moved = try model.configuration()
        XCTAssertNil(moved.apiKey)
        XCTAssertEqual(moved.baseURL.host, "api.deepseek.com")
        XCTAssertEqual(try keys.load(for: "https://api.openai.com"), "sk-openai-secret")
        XCTAssertNil(try keys.load(for: "https://api.deepseek.com"))
        model.apply(preset: .ollama)
        let local = try model.configuration()
        XCTAssertNil(local.apiKey)
        XCTAssertFalse(local.requiresAPIKey)

        model.apply(preset: .deepSeek)
        model.baseURL = "https://user:s3cret@api.openai.com/v1"
        XCTAssertThrowsError(try model.save())
        model.baseURL = "https://api.deepseek.com/v1?api_key=sk-leak"
        XCTAssertThrowsError(try model.save())
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        let blob = stored.values.map { "\($0)" }.joined(separator: "\n")
        XCTAssertFalse(blob.contains("s3cret"))
        XCTAssertFalse(blob.contains("sk-leak"))
        XCTAssertFalse(blob.contains("user:"))
        XCTAssertEqual(stored[ModelPreferenceKey.baseURL] as? String, LLMProviderPreset.openAI.baseURL.absoluteString)
    }

    @MainActor
    func testStealthHidesLaterChunksStopsSpeechAndStillEndsTalking() async throws {
        let speaker = RecordingSpeaker()
        speaker.hold = true
        let queue = StreamingTTSQueue(speaker: speaker)
        let surface = ChatSurface()
        let steps = TwoStepReply()
        let chat = ChatTurnController(tts: queue) { _, _ in steps.stream() }
        chat.needsOnboarding = { false }
        var shown = ""
        chat.onVisibleText = { text in
            guard surface.showReply(text) else { return }
            shown = text
        }
        var silenced = 0
        surface.onEnterStealth = {
            silenced += 1
            chat.cancel()
        }
        var ended = 0
        surface.onEndTalking = { ended += 1 }
        chat.submit("你好")
        speaker.hold = true
        var spins = 0
        while !speaker.parked && spins < 100 {
            try await Task.sleep(for: .milliseconds(10))
            spins += 1
        }
        XCTAssertTrue(speaker.parked)
        XCTAssertEqual(shown, "前半句。")
        let stopsBeforeHide = speaker.stopCount
        surface.setFocusHidden(true)
        steps.finish()
        await chat.waitUntilIdle()
        XCTAssertEqual(shown, "前半句。")
        XCTAssertNil(surface.bubbleText)
        XCTAssertFalse(surface.showReply("后续分片"))
        XCTAssertEqual(silenced, 1)
        XCTAssertGreaterThan(speaker.stopCount, stopsBeforeHide)
        surface.handle(.pushToTalk, .released)
        XCTAssertEqual(ended, 1)
        var began = 0
        surface.onBeginTalking = { began += 1 }
        surface.handle(.pushToTalk, .pressed)
        XCTAssertEqual(began, 0)
    }

    @MainActor
    func testLegacyErrorDoesNotSendPartialAndStaleCancelDoesNotFinishTheNextUtterance() async throws {
        var buffer = LegacyRecognitionBuffer()
        buffer.record(text: "半句", isFinal: false, error: false)
        buffer.record(text: nil, isFinal: false, error: true)
        XCTAssertNil(buffer.deliverable)

        let capture = FakeCapture()
        let voice = VoiceChatCoordinator(
            provider: PartialThenFailRecognizer(), capture: capture, clock: RecordingClock(),
            cue: OrderCue(log: EventLog()), tts: StreamingTTSQueue(speaker: RecordingSpeaker())
        )
        var transcript = ""
        var fallback = ""
        voice.onTranscript = { transcript = $0 }
        voice.onFallback = { fallback = $0 }
        await voice.beginTalking()
        await voice.endTalking()
        XCTAssertTrue(transcript.isEmpty)
        XCTAssertFalse(fallback.isEmpty)

        let waits = UtteranceSpeechWait()
        let old = UUID()
        let first = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waits.park(old, continuation)
            }
        }
        await Task.yield()
        waits.resume(old)
        await first.value
        let newer = UUID()
        let started = Flag()
        let second = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waits.park(newer, continuation)
                started.value = true
            }
        }
        while !started.value { await Task.yield() }
        waits.resume(old)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(waits.isWaiting(newer))
        waits.resume(newer)
        await second.value
        XCTAssertFalse(waits.isWaiting(newer))
    }

    @MainActor
    func testSummaryEditKeepsPinnedBytesAndRefusesCorruptOrExternalChanges() async throws {
        let fixture = try MemoryFixture()
        defer { fixture.close() }
        let pinnedBlock = "<!-- USER_PINNED_START -->\n  锁定  \n<!-- USER_PINNED_END -->"
        let original = "前言\n\(pinnedBlock)\n中间\n<!-- AI_SUMMARY_START -->\n旧摘要\n<!-- AI_SUMMARY_END -->\n尾巴\n"
        try await fixture.store.updateCoreMemoryByUser(original)
        let book = MemoryBookModel(store: fixture.store, memoryDirectory: fixture.memory)
        await book.openCore()
        book.summaryText = "新摘要"
        await book.save()
        let saved = try await fixture.store.coreMemoryMarkdown()
        XCTAssertTrue(saved.contains(pinnedBlock))
        XCTAssertTrue(saved.hasPrefix("前言\n"))
        XCTAssertTrue(saved.contains("\n中间\n"))
        XCTAssertTrue(saved.hasSuffix("尾巴\n"))
        XCTAssertTrue(saved.contains("新摘要"))
        XCTAssertFalse(saved.contains("旧摘要"))

        let broken = "没有标记的正文\n"
        try await fixture.store.updateCoreMemoryByUser(broken)
        await book.openCore()
        XCTAssertFalse(book.editingCore)
        XCTAssertTrue(book.status.contains("标记"))
        book.summaryText = "不该写上"
        await book.save()
        let afterBroken = try await fixture.store.coreMemoryMarkdown()
        XCTAssertEqual(afterBroken, broken)

        try await fixture.store.updateCoreMemoryByUser(original)
        await book.openCore()
        book.summaryText = "外部冲突"
        let external = original + "外部\n"
        try await fixture.store.updateCoreMemoryByUser(external)
        await book.save()
        XCTAssertTrue(book.status.contains("没有覆盖"))
        let afterConflict = try await fixture.store.coreMemoryMarkdown()
        XCTAssertEqual(afterConflict, external)
    }

    private static func bytes(_ text: String) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(Data(text.utf8))
            continuation.finish()
        }
    }
}

@MainActor
private final class RecordingSpeaker: SpeechSynthesizerProtocol {
    var spoken: [String] = []
    var stopCount = 0
    var hold = false
    private(set) var parked = false
    var onStop: () -> Void = {}
    private var gate: CheckedContinuation<Void, Never>?

    func speak(_ text: String) async {
        spoken.append(text)
        guard hold else { return }
        await withCheckedContinuation { continuation in
            gate = continuation
            parked = true
        }
    }

    func stop() {
        stopCount += 1
        onStop()
        hold = false
        gate?.resume()
        gate = nil
    }
}

@MainActor
private final class RecordingClock: VoiceClock {
    var slept: Duration?
    func sleep(_ duration: Duration) async throws { slept = duration }
}

@MainActor
private final class OrderCue: MicCuePlaying {
    let log: EventLog
    init(log: EventLog) { self.log = log }
    func play() { log.events.append("cue") }
}

@MainActor
private final class EventLog {
    var events: [String] = []
}

@MainActor
private final class FakeCapture: SpeechAudioCapturing {
    var bluetooth = false
    var isBluetoothInput: Bool { bluetooth }
    var started = false
    var buffers: [SpeechAudioBuffer] = []
    private var handler: ((SpeechAudioBuffer) -> Void)?

    func start(onBuffer: @escaping (SpeechAudioBuffer) -> Void) async throws {
        started = true
        handler = onBuffer
        buffers.forEach(onBuffer)
    }

    func stop() {}
}

@MainActor
private final class DelayedCapture: SpeechAudioCapturing {
    var isBluetoothInput = false
    private(set) var entered = false
    private(set) var running = false
    private(set) var startCalls = 0
    private var gate: CheckedContinuation<Void, Never>?

    func start(onBuffer: @escaping (SpeechAudioBuffer) -> Void) async throws {
        startCalls += 1
        entered = true
        await withCheckedContinuation { gate = $0 }
        running = true
    }

    func stop() { running = false }
    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
private final class TwoStepReply {
    private var sendRest: (() -> Void)?

    func stream() -> AsyncThrowingStream<LLMOutputChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("前半句。"))
            sendRest = {
                continuation.yield(.text("后半句不该出现。"))
                continuation.finish()
            }
        }
    }

    func finish() {
        sendRest?()
        sendRest = nil
    }
}

@MainActor
private final class PartialThenFailRecognizer: SpeechToTextProvider {
    func availability() async -> SpeechAvailability { .ready(.legacyOnDevice) }
    func transcribe(_ audio: AsyncStream<SpeechAudioBuffer>) -> AsyncThrowingStream<SpeechCaptureEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                for await _ in audio {}
                continuation.yield(.partial("半句"))
                continuation.finish(throwing: SpeechCaptureFailure.recognitionFailed)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
private final class FakeRecognizer: SpeechToTextProvider {
    var availability: SpeechAvailability = .ready(.legacyOnDevice)
    var result: String
    var sampleCount = 0

    init(result: String) { self.result = result }

    func availability() async -> SpeechAvailability { availability }

    func transcribe(_ audio: AsyncStream<SpeechAudioBuffer>) -> AsyncThrowingStream<SpeechCaptureEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                for await buffer in audio {
                    self.sampleCount += buffer.samples.count
                }
                continuation.yield(.final(self.result))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private final class Flag: @unchecked Sendable {
    var value = false
}

private struct LeakMarker: Error, LocalizedError {
    var secret: String
    var errorDescription: String? { "服务器拒绝了 \(secret)" }
}

private final class MemoryKeychain: @unchecked Sendable {
    var updateAttempts = 0
    var addAttempts = 0
    var rejectUpdate = false
    private var slots: [String: Data] = [:]
    var gateway: KeychainGateway {
        KeychainGateway(
            read: { self.slots[$0] },
            update: { origin, data in
                self.updateAttempts += 1
                guard self.slots[origin] != nil else { return .missing }
                if self.rejectUpdate { return .rejected }
                self.slots[origin] = data
                return .updated
            },
            add: { origin, data in
                self.addAttempts += 1
                self.slots[origin] = data
            },
            remove: { self.slots[$0] = nil }
        )
    }
}

private final class ScriptedChatModel: LLMClientProtocol, @unchecked Sendable {
    var text: String
    var requests: [LLMRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    private let lock = NSLock()
    private var stored: [LLMRequest] = []

    init(text: String) { self.text = text }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        lock.lock()
        stored.append(request)
        lock.unlock()
        let text = text
        return AsyncThrowingStream { continuation in
            continuation.yield(.reasoning("不要出声"))
            continuation.yield(.text(text))
            continuation.finish()
        }
    }

    func testConnection() async throws {}
    func detectLocalOllama() async throws -> URL? { nil }
}

private final class MemoryFixture {
    let root: URL
    let memory: URL
    let store: MarkdownMemoryStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pixelpet-stage2-\(UUID().uuidString)", isDirectory: true)
        memory = root.appendingPathComponent("Memory", isDirectory: true)
        store = try MarkdownMemoryStore(memoryDirectory: memory, runtimeDirectory: root.appendingPathComponent("Runtime", isDirectory: true))
    }

    func close() {
        store.stopExternalChangeWatch()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private final class FakeActivation: AppActivationSwitching {
    var policy: NSApplication.ActivationPolicy = .accessory
    var policies: [NSApplication.ActivationPolicy] = []
    var activations = 0
    func setPolicy(_ policy: NSApplication.ActivationPolicy) {
        self.policy = policy
        policies.append(policy)
    }
    func activate() { activations += 1 }
}
