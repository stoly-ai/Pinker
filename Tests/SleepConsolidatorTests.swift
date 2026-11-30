import CryptoKit
import Foundation
import XCTest
@testable import PixelPet

final class SleepConsolidatorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pixelpet-sleep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testDisabledIdleAndEmptyBatchDoNotCallTheModel() async throws {
        let store = try makeStore()
        let llm = ScriptedLLM { _ in Self.quietPlan() }
        let off = consolidator(store: store, llm: llm, enabled: false, ready: true)
        let disabled = try await off.runNow()
        XCTAssertEqual(disabled, .disabled)
        XCTAssertEqual(llm.calls, 0)

        let waiting = consolidator(store: store, llm: llm, enabled: true, ready: false)
        let skipped = try await waiting.runAutomatically()
        XCTAssertEqual(skipped, .skippedNotIdleOrUnplugged)
        XCTAssertEqual(llm.calls, 0)

        let idle = consolidator(store: store, llm: llm, enabled: true, ready: true)
        let empty = try await idle.runNow()
        XCTAssertEqual(empty, .nothingToConsolidate)
        XCTAssertEqual(llm.calls, 0)
        let estimate = try await idle.estimatePendingBatch()
        XCTAssertEqual(estimate.turnCount, 0)
        XCTAssertEqual(estimate.estimatedTokens, 0)
    }

    func testCloudAutomaticRunRechecksPowerAndContinueAfterModelReturns() async throws {
        try await verifyInterruptedAutomaticModelRun(localOnly: false)
    }

    func testOllamaAutomaticRunRechecksPowerAndContinueAfterModelReturns() async throws {
        try await verifyInterruptedAutomaticModelRun(localOnly: true)
    }

    func testAutomaticLegacyResumeRechecksPowerAndContinueBeforeWriting() async throws {
        let store = try makeStore()
        let llm = ScriptedLLM { _ in Self.cardPlan(title: "旧计划", body: "待恢复的卡片", confidence: 0.99) }
        let seed = consolidator(store: store, llm: llm, enabled: true, ready: true)
        try await store.recordTurn(turn(session: "legacy", id: "legacy-turn", text: "记下这个", at: stamp()))
        seed.onBeforeMutation = { throw TransientWriteFailure() }
        do {
            _ = try await seed.runNow()
            XCTFail("应在保存待执行计划后暂停")
        } catch is TransientWriteFailure {}
        let pending = try await store.pendingConsolidationData()
        XCTAssertNotNil(pending)

        for losePower in [true, false] {
            let state = AutomaticRunState()
            let hold = Hold()
            let resumed = SleepConsolidator(
                store: store, client: llm, endpoint: URL(string: "https://example.invalid/v1")!,
                policy: policy(enabled: true, journal: false, localOnly: false),
                conditions: state, legacyMode: true
            )
            resumed.onBeforeMutation = { await hold.wait() }
            try await interruptAutomaticRun(resumed, hold: hold, state: state, losePower: losePower)
            let unchanged = try await store.pendingConsolidationData()
            let watermark = try await store.distillationWatermark()
            let changes = try await store.recentAIChanges(limit: 10)
            let hits = try await store.search("待恢复的卡片", limit: 10)
            XCTAssertEqual(unchanged, pending)
            XCTAssertNil(watermark)
            XCTAssertTrue(changes.isEmpty && hits.isEmpty)
            XCTAssertTrue(try memoryFiles(under: "memories").isEmpty)
        }
        XCTAssertEqual(llm.calls, 1, "恢复已保存的计划不应请求模型")
    }

    func testLegacyResumeDoesNotRepeatWritesWhenConditionsChangeAfterAStep() async throws {
        let store = try makeStore()
        let cardID = try await store.createQuickMemoryCard(from: "原来喜欢绿茶")
        try await store.recordTurn(turn(session: "legacy", id: "resume-turn", text: "现在更喜欢红茶", at: stamp()))
        let llm = ScriptedLLM { _ in
            """
            {
              "summary": "喜欢在下午喝茶",
              "cards": [{"documentID": "\(cardID)", "category": "thoughts",
                         "title": "茶饮", "body": "现在喜欢红茶", "confidence": 0.99}],
              "proposals": [], "journal": null
            }
            """
        }

        // Stop immediately after each completed write, first before the next step, then
        // before advancing the watermark. Each check reads the actual on-disk result.
        for stopAfterSummary in [true, false] {
            let reopened = try makeStore()
            let engine = consolidator(store: reopened, llm: llm, enabled: true, ready: true)
            do {
                _ = try await engine.runAutomatically(shouldContinue: {
                    if stopAfterSummary {
                        let core = try? await reopened.coreMemoryMarkdown()
                        return core?.contains("喜欢在下午喝茶") != true
                    }
                    let card = try? await reopened.documentMarkdown(id: cardID)
                    return card?.contains("现在喜欢红茶") != true
                })
                XCTFail("条件失效后应中止")
            } catch is CancellationError {}

            let changes = try await reopened.recentAIChanges(limit: 10)
            let card = try await reopened.documentMarkdown(id: cardID)
            let watermark = try await reopened.distillationWatermark()
            let pending = try await reopened.pendingConsolidationData()
            XCTAssertEqual(changes.filter { $0.documentID == MarkdownMemoryStore.coreDocumentID }.count, 1)
            XCTAssertEqual(changes.filter { $0.documentID == cardID }.count, stopAfterSummary ? 0 : 1)
            XCTAssertEqual(card.contains("现在喜欢红茶"), !stopAfterSummary)
            XCTAssertNil(watermark)
            XCTAssertNotNil(pending)
        }

        let reopened = try makeStore()
        let engine = consolidator(store: reopened, llm: llm, enabled: true, ready: true)
        guard case .completed(let report) = try await engine.runAutomatically() else {
            return XCTFail("应恢复同一计划并完成")
        }
        let changes = try await reopened.recentAIChanges(limit: 10)
        let watermark = try await reopened.distillationWatermark()
        let pending = try await reopened.pendingConsolidationData()
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(Set(changes.map(\.documentID)), [MarkdownMemoryStore.coreDocumentID, cardID])
        XCTAssertEqual(report.watermarkMessageID, "resume-turn")
        XCTAssertEqual(watermark?.messageID, "resume-turn")
        XCTAssertNil(pending)
        XCTAssertEqual(llm.calls, 1)
    }

    private func verifyInterruptedAutomaticModelRun(localOnly: Bool) async throws {
        let store = try makeStore()
        try await store.recordTurn(turn(session: "auto", id: "automatic-turn", text: "我爱喝茶", at: stamp()))
        let plan = #"{"upserts":[{"text":"喜欢喝茶","category":"preference"}],"removeIDs":[]}"#
        for losePower in [true, false] {
            let state = AutomaticRunState()
            let hold = Hold()
            let llm = ScriptedLLM { _ in
                if localOnly {
                    XCTFail("本机整理不得调用常规模型")
                } else {
                    await hold.wait()
                }
                return plan
            }
            let transport = SSETransport(body: plan).transport
            let local = LLMTransport { request in
                XCTAssertEqual(request.url?.host, "127.0.0.1")
                await hold.wait()
                return try await transport.fetch(request)
            }
            let endpoint = localOnly ? "http://127.0.0.1:11434/v1" : "https://example.invalid/v1"
            let engine = SleepConsolidator(
                store: store, client: llm, endpoint: URL(string: endpoint)!,
                policy: policy(enabled: true, journal: false, localOnly: localOnly),
                conditions: state, localTransport: local
            )
            try await interruptAutomaticRun(engine, hold: hold, state: state, losePower: losePower)
            let entries = try await store.listAboutMe()
            let watermark = try await store.distillationWatermark()
            let pending = try await store.pendingConsolidationData()
            XCTAssertTrue(entries.isEmpty)
            XCTAssertNil(watermark)
            XCTAssertNil(pending)
            XCTAssertFalse(FileManager.default.fileExists(atPath: memoryURL().appendingPathComponent("about-me.json").path))
        }
    }

    private func interruptAutomaticRun(
        _ engine: SleepConsolidator, hold: Hold, state: AutomaticRunState, losePower: Bool
    ) async throws {
        let run = Task { try await engine.runAutomatically(shouldContinue: { await state.enabled }) }
        for _ in 0..<100 where !hold.started {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(hold.started)
        await state.interrupt(losePower: losePower)
        hold.open()
        do {
            let result = try await run.value
            XCTFail("在途条件失效后应停止整理，得到 \(result)")
        } catch is CancellationError {}
    }

    func testLocalOllamaOnlyRejectsRemoteAndAllowsLoopback() async throws {
        let store = try makeStore()
        let decoy = ScriptedLLM { _ in
            XCTFail("不应该把整理发给另一个客户端")
            return Self.quietPlan()
        }
        let blocked = ["https://127.0.0.1:11434/v1", "http://user:pass@127.0.0.1:11434/v1", "http://evil.example/v1", "http://127.0.0.1.evil.com/v1"]
        for raw in blocked {
            let engine = SleepConsolidator(
                store: store,
                client: decoy,
                endpoint: URL(string: raw)!,
                policy: policy(enabled: true, journal: false, localOnly: true),
                conditions: FixedConsolidationCondition(ready: true),
                localTransport: SSETransport(body: Self.quietPlan()).transport,
                legacyMode: true
            )
            let rejected = try await engine.runNow()
            XCTAssertEqual(rejected, .rejectedRemoteEndpoint)
        }
        XCTAssertEqual(decoy.calls, 0)

        let session = try await store.rotateSessionIfIdle(at: stamp(), idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-local", text: "只在本机整理", at: stamp()))
        let seen = URLBox()
        let local = SleepConsolidator(
            store: store,
            client: decoy,
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: false, localOnly: true),
            conditions: FixedConsolidationCondition(ready: true),
            localTransport: SSETransport(body: Self.quietPlan(), seen: seen).transport,
            legacyMode: true
        )
        let done = try await local.runNow()
        guard case .completed = done else {
            XCTFail("本机地址应该允许整理")
            return
        }
        XCTAssertEqual(decoy.calls, 0)
        XCTAssertEqual(seen.value?.host, "127.0.0.1")
        XCTAssertEqual(LoopbackOllama.accepts(URL(string: "http://example.com/steal")!), false)
        let allowed = URL(string: "http://127.0.0.1:11434/v1/chat/completions")!
        let request = URLRequest(url: allowed)
        let redirected = URLRequest(url: URL(string: "http://example.com/steal")!)
        let httpSession = URLSession(configuration: .ephemeral)
        let task = httpSession.dataTask(with: allowed)
        let guardDecision = await LoopbackOllama.RedirectGuard().urlSession(
            httpSession,
            task: task,
            willPerformHTTPRedirection: HTTPURLResponse(url: allowed, statusCode: 302, httpVersion: nil, headerFields: nil)!,
            newRequest: redirected
        )
        XCTAssertNil(guardDecision)
        let stayed = await LoopbackOllama.RedirectGuard().urlSession(
            httpSession,
            task: task,
            willPerformHTTPRedirection: HTTPURLResponse(url: allowed, statusCode: 302, httpVersion: nil, headerFields: nil)!,
            newRequest: request
        )
        XCTAssertEqual(stayed?.url, allowed)
        task.cancel()
    }

    func testWatermarkFollowsMessageIdentityNotLineOrderAndSecondRunIsIdle() async throws {
        let store = try makeStore()
        let llm = ScriptedLLM { prompt in
            if prompt.contains("只有新对话") {
                XCTAssertFalse(prompt.contains("旧行号词甲"))
                return Self.cardPlan(title: "新卡", body: "新对话卡片", confidence: 0.95)
            }
            return Self.cardPlan(title: "旧卡", body: "第一次整理", confidence: 0.95)
        }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-old", text: "旧行号词甲", at: when))
        try await store.recordTurn(turn(session: session, id: "u-mid", text: "旧行号词乙", at: when.addingTimeInterval(2)))
        let first = try await engine.runNow()
        guard case .completed(let report) = first else {
            XCTFail("第一次应该整理完")
            return
        }
        XCTAssertEqual(report.watermarkMessageID, "u-mid")
        let again = try await engine.runNow()
        XCTAssertEqual(again, .nothingToConsolidate)
        XCTAssertEqual(llm.calls, 1)

        let day = dayString(when)
        let file = memoryURL().appendingPathComponent("sessions/\(day).jsonl")
        let original = try String(contentsOf: file, encoding: .utf8)
        let lines = original.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 4)
        let swapped = [lines[2], lines[3], lines[0], lines[1]].joined(separator: "\n") + "\n"
        try swapped.write(to: file, atomically: true, encoding: .utf8)
        try await store.recordTurn(turn(session: session, id: "u-new", text: "只有新对话", at: when.addingTimeInterval(4)))
        let third = try await engine.runNow()
        guard case .completed(let next) = third else {
            XCTFail("换行后只应该整理新对话")
            return
        }
        XCTAssertEqual(next.watermarkMessageID, "u-new")
        XCTAssertEqual(llm.calls, 2)
        let fresh = try await store.search("新对话卡片", limit: 3)
        XCTAssertEqual(fresh.count, 1)
        let fourth = try await engine.runNow()
        XCTAssertEqual(fourth, .nothingToConsolidate)
        XCTAssertEqual(llm.calls, 2)
    }

    func testSafetyRailsKeepPinnedBytesAndDoNotSilentlyDelete() async throws {
        let store = try makeStore()
        let pinned = "<!-- USER_PINNED_START -->\n锁住这句话\n<!-- USER_PINNED_END -->\n"
        try await store.updateCoreMemoryByUser(pinned)
        let noteID = try await store.saveNote(MemoryNote(title: "待删", body: "不能偷偷删掉", tags: []))
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-safe", text: "请整理安全边界", at: when))
        let seed = ScriptedLLM { _ in
            Self.cardPlan(title: "绿茶", body: "喜欢绿茶", confidence: 0.95, category: "preferences")
        }
        let seeded = try await consolidator(store: store, llm: seed, enabled: true, ready: true).runNow()
        guard case .completed = seeded else {
            XCTFail("先要有一张可更新的卡")
            return
        }
        let seededHits = try await store.search("喜欢绿茶", limit: 3)
        let cardID = try XCTUnwrap(seededHits.first?.documentID)
        try await store.recordTurn(turn(session: session, id: "u-safe-2", text: "再整理一次安全边界", at: when.addingTimeInterval(2)))
        let llm = ScriptedLLM { _ in
            """
            {
              "summary": "今天很安静",
              "cards": [
                {"documentID": "\(cardID)", "category": "preferences", "title": "茶", "body": "改成红茶", "confidence": 0.95},
                {"documentID": "\(cardID)", "category": "preferences", "title": "茶", "body": "低把握替换", "confidence": 0.2}
              ],
              "proposals": [
                {"op": "delete", "targetDocumentID": "\(noteID)", "reason": "删掉笔记"},
                {"op": "delete", "targetDocumentID": "MEMORY.md", "reason": "删核心"},
                {"op": "merge", "targetDocumentID": "\(noteID)", "title": "合并候选", "body": "单独的合并候选", "category": "thoughts", "reason": "合并"}
              ],
              "journal": "不该写日记"
            }
            """
        }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        _ = try await engine.runNow()
        let core = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        XCTAssertNotNil(core.range(of: Data("<!-- USER_PINNED_START -->\n锁住这句话\n<!-- USER_PINNED_END -->".utf8)))
        XCTAssertTrue(String(decoding: core, as: UTF8.self).contains("今天很安静"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryURL().appendingPathComponent(noteID).path))
        let noteText = try String(contentsOf: memoryURL().appendingPathComponent(noteID), encoding: .utf8)
        XCTAssertTrue(noteText.contains("不能偷偷删掉"))
        let tea = try String(contentsOf: memoryURL().appendingPathComponent(cardID), encoding: .utf8)
        XCTAssertTrue(tea.contains("改成红茶"))
        XCTAssertFalse(tea.contains("低把握替换"))
        let proposals = try await store.proposals(status: .pending, limit: 10)
        XCTAssertTrue(proposals.contains { if case .delete(let id) = $0.action { return id == noteID } else { return false } })
        XCTAssertFalse(proposals.contains { if case .delete(let id) = $0.action { return id == "MEMORY.md" } else { return false } })
        XCTAssertTrue(proposals.contains { if case .merge = $0.action { return true } else { return false } })
        XCTAssertTrue(proposals.contains { if case .supersede = $0.action { return true } else { return false } })
        let changes = try await store.recentAIChanges(limit: 10)
        let update = try XCTUnwrap(changes.first { $0.documentID == cardID && $0.revertedAt == nil })
        XCTAssertTrue(update.beforeMarkdown.contains("喜欢绿茶"))
        try await store.rollbackAIChange(id: update.changeID)
        let restored = try String(contentsOf: memoryURL().appendingPathComponent(cardID), encoding: .utf8)
        XCTAssertTrue(restored.contains("喜欢绿茶"))
        XCTAssertFalse(restored.contains("改成红茶"))
        let journals = try journalFiles()
        XCTAssertTrue(journals.isEmpty)
    }

    func testJournalSwitchAndMalformedPlanDoesNotAdvanceWatermark() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-journal", text: "写一篇日记", at: when))
        let broken = ScriptedLLM { _ in "这不是 JSON" }
        let engine = SleepConsolidator(
            store: store,
            client: broken,
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: true, localOnly: false),
            conditions: FixedConsolidationCondition(ready: true),
            legacyMode: true
        )
        do {
            _ = try await engine.runNow()
            XCTFail("坏 JSON 应该失败")
        } catch let error as SleepConsolidationError {
            XCTAssertEqual(error, .malformedPlan)
        }
        let watermark = try await store.distillationWatermark()
        XCTAssertNil(watermark)
        XCTAssertTrue(try journalFiles().isEmpty)
        let coreAfter = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))

        let failing = ScriptedLLM { _ in throw URLError(.cannotConnectToHost) }
        let failedEngine = SleepConsolidator(
            store: store,
            client: failing,
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: true, localOnly: false),
            conditions: FixedConsolidationCondition(ready: true),
            legacyMode: true
        )
        do {
            _ = try await failedEngine.runNow()
            XCTFail("模型失败应该报错")
        } catch let error as SleepConsolidationError {
            XCTAssertEqual(error, .modelFailed)
        }
        let stillUnset = try await store.distillationWatermark()
        XCTAssertNil(stillUnset)
        XCTAssertEqual(try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md")), coreAfter)

        let ok = ScriptedLLM { _ in
            """
            {"summary": null, "cards": [], "proposals": [], "journal": "今天的短日记词"}
            """
        }
        let wrote = SleepConsolidator(
            store: store,
            client: ok,
            endpoint: URL(string: "http://localhost:11434/v1")!,
            policy: policy(enabled: true, journal: true, localOnly: false),
            conditions: FixedConsolidationCondition(ready: true),
            legacyMode: true
        )
        _ = try await wrote.runNow()
        let files = try journalFiles()
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].lastPathComponent == "\(dayString(when)).md")
        let hits = try await store.search("短日记词", limit: 3)
        XCTAssertEqual(hits.map(\.kind), [.journal])
        let repeatRun = try await wrote.runNow()
        XCTAssertEqual(repeatRun, .nothingToConsolidate)
        XCTAssertEqual(try journalFiles().count, 1)
    }

    func testMissingWatermarkMessageDoesNotCrashOrRepeatForever() async throws {
        let store = try makeStore()
        let llm = ScriptedLLM { _ in Self.quietPlan() }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-anchor", text: "会被删掉的水位", at: when))
        _ = try await engine.runNow()
        XCTAssertEqual(llm.calls, 1)
        let day = dayString(when)
        let file = memoryURL().appendingPathComponent("sessions/\(day).jsonl")
        try Data().write(to: file)
        try await store.recordTurn(turn(session: session, id: "u-after", text: "水位丢了之后的新话", at: when.addingTimeInterval(3)))
        let degraded = try await engine.runNow()
        guard case .completed = degraded else {
            XCTFail("水位消息被删掉后应该安全继续")
            return
        }
        let calls = llm.calls
        let settled = try await engine.runNow()
        XCTAssertEqual(settled, .nothingToConsolidate)
        XCTAssertEqual(llm.calls, calls)
    }

    func testConcurrentRunIsRejectedAndEstimateMatchesTheBatch() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-est", text: "估算这两轮", at: when))
        try await store.recordTurn(turn(session: session, id: "u-est2", text: "第二轮也算上", at: when.addingTimeInterval(1)))
        let hold = Hold()
        let llm = ScriptedLLM { _ in
            await hold.wait()
            return Self.quietPlan()
        }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        let estimate = try await engine.estimatePendingBatch()
        XCTAssertEqual(estimate.turnCount, 2)
        XCTAssertEqual(estimate.firstDay, dayString(when))
        XCTAssertEqual(estimate.lastDay, dayString(when))
        XCTAssertGreaterThan(estimate.estimatedTokens, 0)
        let first = Task { try await engine.runNow() }
        for _ in 0..<50 where llm.calls == 0 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(llm.calls, 1)
        let second = try await engine.runNow()
        XCTAssertEqual(second, .busy)
        hold.open()
        let finished = try await first.value
        guard case .completed = finished else {
            XCTFail("先开始的那次应该完成")
            return
        }
    }

    func testCardAndJournalWritesStayOnTheAnchoredRoot() async throws {
        let store = try makeStore()
        let memory = memoryURL()
        let moved = root.appendingPathComponent("Memory-moved", isDirectory: true)
        try FileManager.default.moveItem(at: memory, to: moved)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        let card = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "thoughts",
            title: "锚定卡",
            body: "锚定卡片词",
            stableKey: "aabbccddeeff00112233"
        )
        let journal = try await store.writeConsolidationJournal(day: dayString(stamp()), body: "锚定日记词")
        let cardFile = moved.appendingPathComponent(card)
        let journalFile = moved.appendingPathComponent(journal)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cardFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: journalFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: memory.appendingPathComponent(card).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: memory.appendingPathComponent(journal).path))
        let cardText = try String(contentsOf: cardFile, encoding: .utf8)
        XCTAssertTrue(cardText.contains("锚定卡片词"))
    }

    func testMalformedPlanDoesNotAdvanceAnExistingWatermark() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-bad", text: "坏计划", at: when))
        let original = MemoryDistillationWatermark(messageID: "kept-id", contentHash: "kept-hash")
        try await store.setDistillationWatermark(original)
        let payloads = [
            #"{"cards":"wrong-type"}"#,
            #"{"cards":[],"proposals":[{"op":"archive","targetDocumentID":"notes/a.md"}]}"#,
            #"{"cards":[{"title":"越界","body":"不行","confidence":1.5}]}"#,
        ]
        for payload in payloads {
            let engine = consolidator(store: store, llm: ScriptedLLM { _ in payload }, enabled: true, ready: true)
            do {
                _ = try await engine.runNow()
                XCTFail("非法计划应该报错")
            } catch let error as SleepConsolidationError {
                XCTAssertEqual(error, .malformedPlan)
            }
            let mark = try await store.distillationWatermark()
            XCTAssertEqual(mark, original)
        }
    }

    func testPartialFailureRetriesOnceAndCancelOrDeletedWatermarkDoesNotReplay() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-batch", text: "同一批", at: when))
        let plan = """
        {"summary": null, "cards": [
          {"category": "thoughts", "title": "第一张", "body": "只该有一张", "confidence": 0.95},
          {"documentID": "memories/thoughts/missing.md", "category": "thoughts", "title": "没有", "body": "不存在", "confidence": 0.99}
        ], "proposals": [], "journal": null}
        """
        let engine = consolidator(store: store, llm: ScriptedLLM { _ in plan }, enabled: true, ready: true)
        for _ in 0..<2 {
            do {
                _ = try await engine.runNow()
                XCTFail("不存在的目标应该在落盘前拒绝")
            } catch let error as SleepConsolidationError {
                XCTAssertEqual(error, .malformedPlan)
            }
        }
        XCTAssertTrue(try memoryFiles(under: "memories").isEmpty)
        let pending = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(pending)
        let unset = try await store.distillationWatermark()
        XCTAssertNil(unset)

        let hold = Hold()
        let cancelling = consolidator(store: store, llm: ScriptedLLM { _ in Self.quietPlan() }, enabled: true, ready: true)
        cancelling.onBeforeMutation = { await hold.wait() }
        let task = Task { try await cancelling.runNow() }
        for _ in 0..<50 where !hold.started {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        task.cancel()
        hold.open()
        do {
            _ = try await task.value
            XCTFail("取消后不应该完成")
        } catch is CancellationError {
        }
        let stillUnset = try await store.distillationWatermark()
        XCTAssertNil(stillUnset)

        let replayRoot = root.appendingPathComponent("replay", isDirectory: true)
        try FileManager.default.createDirectory(at: replayRoot, withIntermediateDirectories: true)
        let older = try MarkdownMemoryStore(
            memoryDirectory: replayRoot.appendingPathComponent("Memory"),
            runtimeDirectory: replayRoot.appendingPathComponent("Runtime"),
            now: { Date(timeIntervalSince1970: 1_796_000_000) },
            calendar: utcCalendar()
        )
        let olderSession = try await older.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await older.recordTurn(turn(session: olderSession, id: "u-old", text: "更早的旧轮次甲", at: when))
        try await older.recordTurn(turn(session: olderSession, id: "u-mark", text: "水位那一轮", at: when.addingTimeInterval(1)))
        let first = consolidator(store: older, llm: ScriptedLLM { _ in Self.quietPlan() }, enabled: true, ready: true)
        _ = try await first.runNow()
        let day = dayString(when)
        let file = replayRoot.appendingPathComponent("Memory/sessions/\(day).jsonl")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 4)
        let kept = lines.prefix(2).joined(separator: "\n") + "\n"
        try kept.write(to: file, atomically: true, encoding: .utf8)
        try await older.recordTurn(turn(session: olderSession, id: "u-new", text: "水位丢了之后的新话", at: when.addingTimeInterval(3)))
        let replay = ScriptedLLM { prompt in
            XCTAssertFalse(prompt.contains("更早的旧轮次甲"))
            XCTAssertTrue(prompt.contains("水位丢了之后的新话"))
            return Self.quietPlan()
        }
        let second = consolidator(store: older, llm: replay, enabled: true, ready: true)
        let continued = try await second.runNow()
        guard case .completed = continued else {
            XCTFail("删掉水位后只应该整理新对话")
            return
        }
        XCTAssertEqual(replay.calls, 1)
    }

    func testLowConfidenceReplacementLandsOnlyAfterApproval() async throws {
        let store = try makeStore()
        let when = stamp()
        let kept = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "保留",
            body: "原卡保留词",
            stableKey: "1111111111111111111111111111111111111111111111111111111111111111"
        )
        let replaced = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "替换",
            body: "原卡替换词",
            stableKey: "2222222222222222222222222222222222222222222222222222222222222222"
        )
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-proposal", text: "请给两个低把握建议", at: when))
        let plan = """
        {"summary": null, "cards": [
          {"documentID": "\(replaced)", "category": "preferences", "title": "新内容", "body": "批准后的新词", "confidence": 0.2},
          {"documentID": "\(kept)", "category": "preferences", "title": "别动", "body": "拒绝后的新词", "confidence": 0.1}
        ], "proposals": [], "journal": null}
        """
        _ = try await consolidator(store: store, llm: ScriptedLLM { _ in plan }, enabled: true, ready: true).runNow()
        let before = try await store.search("原卡替换词", limit: 3)
        XCTAssertEqual(before.map(\.documentID), [replaced])
        let hidden = try await store.search("批准后的新词", limit: 3)
        XCTAssertTrue(hidden.isEmpty)
        let proposals = try await store.proposals(status: .pending, limit: 10)
        let approve = try XCTUnwrap(proposals.first { action in
            if case .supersede(let target, let replacement) = action.action { return target == replaced && replacement != target }
            return false
        })
        let reject = try XCTUnwrap(proposals.first { action in
            if case .supersede(let target, _) = action.action { return target == kept }
            return false
        })
        _ = try await store.resolveProposal(id: approve.id, decision: .approve)
        _ = try await store.resolveProposal(id: reject.id, decision: .reject)
        let landed = try await store.search("批准后的新词", limit: 3)
        XCTAssertEqual(landed.count, 1)
        XCTAssertNotEqual(landed.first?.documentID, replaced)
        let oldGone = try await store.search("原卡替换词", limit: 3)
        XCTAssertTrue(oldGone.isEmpty)
        let stillThere = try await store.search("原卡保留词", limit: 3)
        XCTAssertEqual(stillThere.map(\.documentID), [kept])
        let rejectedText = try await store.search("拒绝后的新词", limit: 3)
        XCTAssertTrue(rejectedText.isEmpty)
    }

    func testBracketedIPv6LoopbackUsesTheSelectedLocalModel() async throws {
        let endpoint = try XCTUnwrap(URL(string: "http://[::1]:11434/v1"))
        XCTAssertTrue(LoopbackOllama.accepts(endpoint))
        let store = try makeStore()
        let session = try await store.rotateSessionIfIdle(at: stamp(), idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-ipv6", text: "用指定的本机模型", at: stamp()))
        let decoy = ScriptedLLM { _ in
            XCTFail("不应该把整理发给另一个客户端")
            return Self.quietPlan()
        }
        let seen = URLBox()
        let captured = DataBox()
        let engine = SleepConsolidator(
            store: store,
            client: decoy,
            endpoint: endpoint,
            policy: SleepConsolidationPolicy(
                isEnabled: true,
                localOllamaOnly: true,
                writeDailyJournal: false,
                highConfidenceThreshold: 0.8,
                idleThreshold: 600,
                localModelName: "pet-local"
            ),
            conditions: FixedConsolidationCondition(ready: true),
            localTransport: SSETransport(body: Self.quietPlan(), seen: seen, captured: captured).transport,
            legacyMode: true
        )
        let done = try await engine.runNow()
        guard case .completed = done else {
            XCTFail("带方括号的 IPv6 本机地址应该通过")
            return
        }
        XCTAssertEqual(decoy.calls, 0)
        let requested = try XCTUnwrap(seen.value)
        XCTAssertTrue(LoopbackOllama.accepts(requested))
        let data = try XCTUnwrap(captured.value)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "pet-local")
    }

    func testConfidenceEndpointsZeroAndOneParseAndBooleansDoNot() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-bound", text: "端点置信度", at: when))
        let kept = MemoryDistillationWatermark(messageID: "kept-id", contentHash: "kept-hash")
        try await store.setDistillationWatermark(kept)
        let booleans = [
            #"{"cards":[{"title":"布尔","body":"不该写入","confidence":true}]}"#,
            #"{"cards":[{"title":"布尔","body":"不该写入","confidence":false}]}"#,
        ]
        for payload in booleans {
            let engine = consolidator(store: store, llm: ScriptedLLM { _ in payload }, enabled: true, ready: true)
            do {
                _ = try await engine.runNow()
                XCTFail("布尔置信度应该报错")
            } catch let error as SleepConsolidationError {
                XCTAssertEqual(error, .malformedPlan)
            }
            let mark = try await store.distillationWatermark()
            XCTAssertEqual(mark, kept)
        }
        XCTAssertTrue(try memoryFiles(under: "memories").isEmpty)

        let zero = consolidator(
            store: store,
            llm: ScriptedLLM { _ in Self.cardPlan(title: "零", body: "置信度零", confidence: 0) },
            enabled: true,
            ready: true
        )
        let parsedZero = try await zero.runNow()
        guard case .completed(let zeroReport) = parsedZero else {
            XCTFail("置信度 0 应该能解析")
            return
        }
        XCTAssertEqual(zeroReport.watermarkMessageID, "u-bound")

        try await store.recordTurn(turn(session: session, id: "u-one", text: "置信度一", at: when.addingTimeInterval(2)))
        let one = consolidator(
            store: store,
            llm: ScriptedLLM { _ in Self.cardPlan(title: "一", body: "置信度一的卡片", confidence: 1) },
            enabled: true,
            ready: true
        )
        let parsedOne = try await one.runNow()
        guard case .completed(let oneReport) = parsedOne else {
            XCTFail("置信度 1 应该能解析")
            return
        }
        XCTAssertEqual(oneReport.watermarkMessageID, "u-one")
        let hits = try await store.search("置信度一的卡片", limit: 3)
        XCTAssertEqual(hits.count, 1)
    }

    func testRetryResumesTheSavedPlanWithoutCallingTheModelAgain() async throws {
        let store = try makeStore()
        let when = stamp()
        let existing = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "thoughts",
            title: "已有",
            body: "原来的正文",
            stableKey: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
        )
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-resume", text: "第一轮原话", at: when))
        let calls = CallCount()
        let gate = FailGate(failAt: 2)
        let failing = """
        {"summary": null, "cards": [
          {"category": "thoughts", "title": "第一张", "body": "只该有一张", "confidence": 0.95},
          {"documentID": "\(existing)", "category": "thoughts", "title": "已有", "body": "更新后的正文", "confidence": 0.99}
        ], "proposals": [], "journal": null}
        """
        let llm = ScriptedLLM { _ in
            calls.value += 1
            if calls.value > 1 {
                return Self.cardPlan(title: "改写", body: "不该出现的新卡", confidence: 0.95)
            }
            return failing
        }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        engine.onBeforeMutation = { try gate.check() }
        do {
            _ = try await engine.runNow()
            XCTFail("第二次写入应该瞬时失败")
        } catch is TransientWriteFailure {
        }
        XCTAssertEqual(llm.calls, 1)
        XCTAssertEqual(calls.value, 1)
        let created = try memoryFiles(under: "memories").filter { url in
            (try? String(contentsOf: url, encoding: .utf8))?.contains("只该有一张") == true
        }
        XCTAssertEqual(created.count, 1)
        try await store.recordTurn(turn(session: session, id: "u-extra", text: "失败后又聊了一轮", at: when.addingTimeInterval(3)))
        let resumed = try await engine.runNow()
        guard case .completed(let report) = resumed else {
            XCTFail("瞬时失败后应该续做原来的计划")
            return
        }
        XCTAssertEqual(report.watermarkMessageID, "u-resume")
        XCTAssertEqual(llm.calls, 1)
        XCTAssertEqual(calls.value, 1)
        let again = try memoryFiles(under: "memories").filter { url in
            (try? String(contentsOf: url, encoding: .utf8))?.contains("只该有一张") == true
        }
        XCTAssertEqual(again.count, 1)
        let updated = try String(contentsOf: memoryURL().appendingPathComponent(existing), encoding: .utf8)
        XCTAssertTrue(updated.contains("更新后的正文"))
        XCTAssertFalse(updated.contains("不该出现的新卡"))
        let mark = try await store.distillationWatermark()
        XCTAssertEqual(mark?.messageID, "u-resume")
        let stillPending = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(stillPending)
    }

    func testFinishedBatchCommitsWatermarkAndProcessedIDsTogether() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-done", text: "整理完这一轮", at: when))
        let engine = consolidator(store: store, llm: ScriptedLLM { _ in Self.quietPlan() }, enabled: true, ready: true)
        let done = try await engine.runNow()
        guard case .completed(let report) = done else {
            XCTFail("应该整理完")
            return
        }
        XCTAssertEqual(report.watermarkMessageID, "u-done")
        let mark = try await store.distillationWatermark()
        XCTAssertEqual(mark?.messageID, "u-done")
        let processed = try await store.consolidationProcessedMessageIDs()
        XCTAssertTrue(processed.contains("u-done"))
        let pending = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(pending)
    }

    func testRebuildIndexKeepsPendingApprovedAndRejectedSearchResults() async throws {
        let store = try makeStore()
        let when = stamp()
        let kept = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "保留",
            body: "原卡保留词",
            stableKey: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        )
        let replaced = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "替换",
            body: "原卡替换词",
            stableKey: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-rebuild", text: "重建前的建议", at: when))
        let plan = """
        {"summary": null, "cards": [
          {"documentID": "\(replaced)", "category": "preferences", "title": "新内容", "body": "批准后的新词", "confidence": 0.2},
          {"documentID": "\(kept)", "category": "preferences", "title": "别动", "body": "拒绝后的新词", "confidence": 0.1}
        ], "proposals": [], "journal": null}
        """
        _ = try await consolidator(store: store, llm: ScriptedLLM { _ in plan }, enabled: true, ready: true).runNow()
        let queries = ["原卡替换词", "批准后的新词", "原卡保留词", "拒绝后的新词"]
        XCTAssertTrue(try fileText(containing: "批准后的新词").contains("proposal_status: \"pending\""))
        XCTAssertTrue(try fileText(containing: "拒绝后的新词").contains("proposal_status: \"pending\""))
        let pending = try await searchSnapshot(store, queries)
        try await store.rebuildIndex()
        let pendingAfter = try await searchSnapshot(store, queries)
        XCTAssertEqual(pendingAfter, pending)

        let proposals = try await store.proposals(status: .pending, limit: 10)
        let approve = try XCTUnwrap(proposals.first { action in
            if case .supersede(let target, let replacement) = action.action { return target == replaced && replacement != target }
            return false
        })
        _ = try await store.resolveProposal(id: approve.id, decision: .approve)
        XCTAssertTrue(try fileText(containing: "批准后的新词").contains("proposal_status: \"approved\""))
        XCTAssertFalse(try fileText(containing: "批准后的新词").contains("invalid_at:"))
        XCTAssertTrue(try fileText(containing: "原卡替换词").contains("invalid_at:"))
        let approved = try await searchSnapshot(store, queries)
        try await store.rebuildIndex()
        let approvedAfter = try await searchSnapshot(store, queries)
        XCTAssertEqual(approvedAfter, approved)
        let approvedHits = try await store.search("批准后的新词", limit: 3)
        XCTAssertEqual(approvedHits.count, 1)
        let replacedHits = try await store.search("原卡替换词", limit: 3)
        XCTAssertTrue(replacedHits.isEmpty)

        let reject = try XCTUnwrap(proposals.first { action in
            if case .supersede(let target, _) = action.action { return target == kept }
            return false
        })
        _ = try await store.resolveProposal(id: reject.id, decision: .reject)
        XCTAssertTrue(try fileText(containing: "拒绝后的新词").contains("proposal_status: \"rejected\""))
        let rejected = try await searchSnapshot(store, queries)
        try await store.rebuildIndex()
        let rejectedAfter = try await searchSnapshot(store, queries)
        XCTAssertEqual(rejectedAfter, rejected)
        let keptHits = try await store.search("原卡保留词", limit: 3)
        XCTAssertEqual(keptHits.map(\.documentID), [kept])
        let rejectedHits = try await store.search("拒绝后的新词", limit: 3)
        XCTAssertTrue(rejectedHits.isEmpty)
    }

    func testMergeAndSupersedeWithoutADistinctCandidateAreRejected() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-missing", text: "缺候选", at: when))
        let kept = MemoryDistillationWatermark(messageID: "kept-id", contentHash: "kept-hash")
        try await store.setDistillationWatermark(kept)
        let payloads = [
            #"{"summary":null,"cards":[],"proposals":[{"op":"merge","targetDocumentID":"notes/a.md","reason":"缺候选"}],"journal":null}"#,
            #"{"summary":null,"cards":[],"proposals":[{"op":"supersede","targetDocumentID":"notes/a.md","reason":"缺候选"}],"journal":null}"#,
            #"{"summary":null,"cards":[],"proposals":[{"op":"merge","targetDocumentID":"notes/a.md","replacementDocumentID":"notes/a.md","reason":"同一个"}],"journal":null}"#,
            #"{"summary":null,"cards":[],"proposals":[{"op":"supersede","targetDocumentID":"notes/a.md","replacementDocumentID":"","reason":"空"}],"journal":null}"#,
        ]
        for payload in payloads {
            let engine = consolidator(store: store, llm: ScriptedLLM { _ in payload }, enabled: true, ready: true)
            do {
                _ = try await engine.runNow()
                XCTFail("没有独立候选的合并或取代应该拒绝")
            } catch let error as SleepConsolidationError {
                XCTAssertEqual(error, .malformedPlan)
            }
            let mark = try await store.distillationWatermark()
            XCTAssertEqual(mark, kept)
            let pending = try await store.hasPendingConsolidationJob()
            XCTAssertFalse(pending)
        }
    }

    func testConditionalCoreMemoryUpdateRejectsAnInterleavedWrite() async throws {
        let store = try makeStore()
        let original = "<!-- USER_PINNED_START -->\n锁住\n<!-- USER_PINNED_END -->\n摘要甲\n"
        try await store.updateCoreMemoryByUser(original)
        let opened = try await store.coreMemoryMarkdown()
        let hash = sha256(opened)
        let newer = opened + "别人先改了\n"
        try await store.updateCoreMemoryByUser(newer)
        do {
            try await store.updateCoreMemoryByUser(opened + "我的修改\n", expectedOriginalHash: hash)
            XCTFail("哈希对不上应该冲突")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .rollbackConflict)
        }
        let kept = try await store.coreMemoryMarkdown()
        XCTAssertTrue(kept.contains("别人先改了"))
        XCTAssertFalse(kept.contains("我的修改"))
        try await store.updateCoreMemoryByUser(kept + "对上了\n", expectedOriginalHash: sha256(kept))
        let saved = try await store.coreMemoryMarkdown()
        XCTAssertTrue(saved.contains("对上了"))
        XCTAssertTrue(saved.contains("别人先改了"))
        XCTAssertTrue(saved.contains("锁住"))
    }

    func testPausedConsolidatorCannotWriteAfterAnotherInstanceRuns() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-old", text: "清空前的对话", at: when))
        let oldPlan = """
        {"summary": "清空前的旧摘要", "cards": [
          {"category": "thoughts", "title": "旧卡", "body": "清空前的旧卡片", "confidence": 0.95}
        ], "proposals": [], "journal": "清空前的旧日记"}
        """
        let hold = Hold()
        let older = SleepConsolidator(
            store: store,
            client: ScriptedLLM { _ in oldPlan },
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: true, localOnly: false),
            conditions: FixedConsolidationCondition(ready: true),
            legacyMode: true
        )
        older.onBeforeMutation = { await hold.wait() }
        let paused = Task { try await older.runNow() }
        for _ in 0..<50 where !hold.started {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(hold.started)
        try await store.clearAllMemories()
        let freshSession = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: freshSession, id: "u-new", text: "清空后的新对话", at: when))
        let newer = consolidator(
            store: store,
            llm: ScriptedLLM { _ in #"{"summary":"清空后的新摘要","cards":[],"proposals":[],"journal":null}"# },
            enabled: true,
            ready: true
        )
        let finished = try await newer.runNow()
        guard case .completed = finished else {
            XCTFail("清空后的新整理应该能写完")
            return
        }
        hold.open()
        do {
            _ = try await paused.value
            XCTFail("清空前暂停的整理不该在新整理之后写回")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .consolidationCleared)
        }
        let core = try await store.coreMemoryMarkdown()
        XCTAssertTrue(core.contains("清空后的新摘要"))
        XCTAssertFalse(core.contains("清空前的旧摘要"))
        let cards = try memoryFiles(under: "memories")
        XCTAssertTrue(cards.isEmpty)
        let journals = try journalFiles()
        XCTAssertTrue(journals.isEmpty)
        let parked = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(parked)
    }

    func testUpdatingANoteIsRejectedBeforeThePlanIsSaved() async throws {
        let store = try makeStore()
        let noteID = try await store.saveNote(MemoryNote(title: "记事", body: "笔记原文", tags: []))
        XCTAssertTrue(noteID.hasPrefix("notes/"))
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-note", text: "不要改笔记", at: when))
        let plan = """
        {"summary": null, "cards": [
          {"documentID": "\(noteID)", "category": "thoughts", "title": "改笔记", "body": "不该写进笔记", "confidence": 0.95}
        ], "proposals": [], "journal": null}
        """
        let engine = consolidator(store: store, llm: ScriptedLLM { _ in plan }, enabled: true, ready: true)
        do {
            _ = try await engine.runNow()
            XCTFail("指向笔记的更新应该在落盘前被拒绝")
        } catch let error as SleepConsolidationError {
            XCTAssertEqual(error, .malformedPlan)
        }
        let parked = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(parked)
        let mark = try await store.distillationWatermark()
        XCTAssertNil(mark)
        let note = try await store.documentMarkdown(id: noteID)
        XCTAssertTrue(note.contains("笔记原文"))
        XCTAssertFalse(note.contains("不该写进笔记"))
        do {
            _ = try await store.applyHighConfidenceCard(
                existingDocumentID: noteID,
                category: "thoughts",
                title: "改笔记",
                body: "不该写进笔记"
            )
            XCTFail("直接更新笔记也应该被拒绝")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .pathEscape)
        }
        try await store.recordTurn(turn(session: session, id: "u-after-note", text: "后面的新对话", at: when.addingTimeInterval(2)))
        let done = try await consolidator(
            store: store,
            llm: ScriptedLLM { _ in Self.quietPlan() },
            enabled: true,
            ready: true
        ).runNow()
        guard case .completed(let report) = done else {
            XCTFail("拒绝笔记更新后，新对话应该还能整理")
            return
        }
        XCTAssertEqual(report.watermarkMessageID, "u-after-note")
        let kept = try await store.documentMarkdown(id: noteID)
        XCTAssertTrue(kept.contains("笔记原文"))
    }

    func testHighConfidenceUpdateCannotPublishAPendingCandidate() async throws {
        let store = try makeStore()
        let ordinary = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "普通卡",
            body: "普通可更新正文",
            stableKey: String(repeating: "b", count: 64)
        )
        let candidate = try await store.stageReplacementCard(
            category: "thoughts",
            title: "待审候选",
            body: "不该被搜到的候选正文",
            stableKey: String(repeating: "a", count: 64)
        )
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-candidate", text: "不要提前发布候选", at: when))
        let plan = """
        {"summary": null, "cards": [
          {"documentID": "\(candidate)", "category": "thoughts", "title": "待审候选", "body": "偷偷改成可搜索", "confidence": 0.99}
        ], "proposals": [], "journal": null}
        """
        let llm = ScriptedLLM { _ in plan }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        do {
            _ = try await engine.runNow()
            XCTFail("高把握更新待审候选应该被拒绝")
        } catch let error as SleepConsolidationError {
            XCTAssertEqual(error, .malformedPlan)
        }
        let prompt = llm.prompts.joined(separator: "\n")
        XCTAssertTrue(prompt.contains(ordinary))
        XCTAssertFalse(prompt.contains(candidate))
        let hidden = try await store.search("不该被搜到的候选正文", limit: 5)
        XCTAssertTrue(hidden.isEmpty)
        let visible = try await store.search("普通可更新正文", limit: 3)
        XCTAssertEqual(visible.map(\.documentID), [ordinary])
        do {
            _ = try await store.applyHighConfidenceCard(
                existingDocumentID: candidate,
                category: "thoughts",
                title: "待审候选",
                body: "偷偷改成可搜索"
            )
            XCTFail("直接重写待审候选也应该被拒绝")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .pathEscape)
        }
        try await store.rebuildIndex()
        let after = try await store.search("不该被搜到的候选正文", limit: 5)
        XCTAssertTrue(after.isEmpty)
        let stillOrdinary = try await store.search("普通可更新正文", limit: 3)
        XCTAssertEqual(stillOrdinary.map(\.documentID), [ordinary])
        let text = try String(contentsOf: memoryURL().appendingPathComponent(candidate), encoding: .utf8)
        XCTAssertTrue(text.contains("proposal_status"))
        XCTAssertTrue(text.contains("pending"))
        XCTAssertTrue(text.contains("invalid_at"))
        XCTAssertFalse(text.contains("偷偷改成可搜索"))
        let parked = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(parked)
        try await store.recordTurn(turn(session: session, id: "u-after-candidate", text: "候选被拒后继续聊", at: when.addingTimeInterval(2)))
        let done = try await consolidator(
            store: store,
            llm: ScriptedLLM { _ in Self.quietPlan() },
            enabled: true,
            ready: true
        ).runNow()
        guard case .completed(let report) = done else {
            XCTFail("拒绝候选更新后，新对话应该还能整理")
            return
        }
        XCTAssertEqual(report.watermarkMessageID, "u-after-candidate")
    }

    func testLegacyIndexOnlyInvalidCardStaysOutOfTheCatalogAndSearch() async throws {
        let store = try makeStore()
        let ordinary = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "普通卡",
            body: "还能看见的普通卡",
            stableKey: String(repeating: "c", count: 64)
        )
        let legacy = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "thoughts",
            title: "旧卡",
            body: "只在索引里失效的旧卡",
            stableKey: String(repeating: "d", count: 64)
        )
        let visible = try await store.search("只在索引里失效的旧卡", limit: 3)
        XCTAssertEqual(visible.map(\.documentID), [legacy])
        try await store.markIndexInvalidWithoutFile(id: legacy, at: stamp())
        let before = try String(contentsOf: memoryURL().appendingPathComponent(legacy), encoding: .utf8)
        XCTAssertFalse(before.contains("invalid_at"))
        XCTAssertFalse(before.contains("proposal_status"))
        let hidden = try await store.search("只在索引里失效的旧卡", limit: 3)
        XCTAssertTrue(hidden.isEmpty)

        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-legacy", text: "不要改旧卡", at: when))
        let plan = """
        {"summary": null, "cards": [
          {"documentID": "\(legacy)", "category": "thoughts", "title": "旧卡", "body": "不该写回来", "confidence": 0.95}
        ], "proposals": [], "journal": null}
        """
        let llm = ScriptedLLM { _ in plan }
        do {
            _ = try await consolidator(store: store, llm: llm, enabled: true, ready: true).runNow()
            XCTFail("只在索引里失效的旧卡不应该被高把握更新")
        } catch let error as SleepConsolidationError {
            XCTAssertEqual(error, .malformedPlan)
        }
        let prompt = llm.prompts.joined(separator: "\n")
        XCTAssertTrue(prompt.contains(ordinary))
        XCTAssertFalse(prompt.contains(legacy))
        do {
            _ = try await store.applyHighConfidenceCard(
                existingDocumentID: legacy,
                category: "thoughts",
                title: "旧卡",
                body: "不该写回来"
            )
            XCTFail("直接更新只在索引里失效的旧卡也应该被拒绝")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .pathEscape)
        }
        let untouched = try String(contentsOf: memoryURL().appendingPathComponent(legacy), encoding: .utf8)
        XCTAssertFalse(untouched.contains("invalid_at"))
        XCTAssertTrue(untouched.contains("只在索引里失效的旧卡"))
        XCTAssertFalse(untouched.contains("不该写回来"))

        try await store.rebuildIndex()
        let after = try await store.search("只在索引里失效的旧卡", limit: 3)
        XCTAssertTrue(after.isEmpty)
        let kept = try await store.search("还能看见的普通卡", limit: 3)
        XCTAssertEqual(kept.map(\.documentID), [ordinary])
        let parked = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(parked)
    }

    func testClearAllMemoriesDropsThePendingPlanAndStopsAnInFlightWrite() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-clear", text: "清空前的对话", at: when))
        let plan = """
        {"summary": "清空前的摘要", "cards": [
          {"category": "thoughts", "title": "旧卡", "body": "清空前的卡片", "confidence": 0.95}
        ], "proposals": [], "journal": "清空前的日记"}
        """
        let llm = ScriptedLLM { _ in plan }
        let engine = SleepConsolidator(
            store: store,
            client: llm,
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: true, localOnly: false),
            conditions: FixedConsolidationCondition(ready: true),
            legacyMode: true
        )
        let gate = FailGate(failAt: 1)
        engine.onBeforeMutation = { try gate.check() }
        do {
            _ = try await engine.runNow()
            XCTFail("应该在落盘前停住，把计划留在库里")
        } catch is TransientWriteFailure {
        }
        XCTAssertEqual(llm.calls, 1)
        let parked = try await store.hasPendingConsolidationJob()
        XCTAssertTrue(parked)
        try await store.clearAllMemories()
        let cleared = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(cleared)
        let idle = try await engine.runNow()
        XCTAssertEqual(idle, .nothingToConsolidate)
        XCTAssertEqual(llm.calls, 1)
        let core = try await store.coreMemoryMarkdown()
        XCTAssertFalse(core.contains("清空前的摘要"))
        XCTAssertTrue(try memoryFiles(under: "memories").isEmpty)
        XCTAssertTrue(try journalFiles().isEmpty)

        let liveSession = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: liveSession, id: "u-live", text: "清空后又说了一句", at: when))
        let hold = Hold()
        let live = SleepConsolidator(
            store: store,
            client: ScriptedLLM { _ in plan },
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: true, localOnly: false),
            conditions: FixedConsolidationCondition(ready: true),
            legacyMode: true
        )
        live.onBeforeMutation = { await hold.wait() }
        let task = Task { try await live.runNow() }
        for _ in 0..<50 where !hold.started {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await store.clearAllMemories()
        hold.open()
        do {
            _ = try await task.value
            XCTFail("清空之后正在进行的整理不应该写回")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .consolidationCleared)
        }
        let after = try await store.coreMemoryMarkdown()
        XCTAssertFalse(after.contains("清空前的摘要"))
        XCTAssertTrue(try memoryFiles(under: "memories").isEmpty)
        XCTAssertTrue(try journalFiles().isEmpty)
    }

    func testDiscardPendingPlanLetsTheNextRunAskTheModelAgain() async throws {
        let store = try makeStore()
        let when = stamp()
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-drop", text: "先停住", at: when))
        let calls = CallCount()
        let llm = ScriptedLLM { _ in
            calls.value += 1
            if calls.value == 1 {
                return #"{"summary":"不该写回来的摘要","cards":[],"proposals":[],"journal":null}"#
            }
            return Self.quietPlan()
        }
        let engine = consolidator(store: store, llm: llm, enabled: true, ready: true)
        let gate = FailGate(failAt: 1)
        engine.onBeforeMutation = { try gate.check() }
        do {
            _ = try await engine.runNow()
            XCTFail("第一次应该停在落盘前")
        } catch is TransientWriteFailure {
        }
        try await engine.discardPendingPlan()
        let parked = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(parked)
        engine.onBeforeMutation = nil
        let done = try await engine.runNow()
        guard case .completed = done else {
            XCTFail("丢掉旧计划后应该重新整理")
            return
        }
        XCTAssertEqual(llm.calls, 2)
        let core = try await store.coreMemoryMarkdown()
        XCTAssertFalse(core.contains("不该写回来的摘要"))
    }

    func testRejectingAProposalDoesNotHideOrdinaryCards() async throws {
        let store = try makeStore()
        let when = stamp()
        let first = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "甲",
            body: "普通卡甲",
            stableKey: "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
        )
        let second = try await store.applyHighConfidenceCard(
            existingDocumentID: nil,
            category: "preferences",
            title: "乙",
            body: "普通卡乙",
            stableKey: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        )
        let merge = try await store.submitProposal(
            action: .merge(targetDocumentID: first, replacementDocumentID: second),
            reason: "误把普通卡当候选"
        )
        _ = try await store.resolveProposal(id: merge.id, decision: .reject)
        let supersede = try await store.submitProposal(
            action: .supersede(targetDocumentID: second, replacementDocumentID: first),
            reason: "再误用一次"
        )
        _ = try await store.resolveProposal(id: supersede.id, decision: .reject)
        let before = [
            try await store.search("普通卡甲", limit: 3).map(\.documentID),
            try await store.search("普通卡乙", limit: 3).map(\.documentID),
        ]
        XCTAssertEqual(before, [[first], [second]])
        try await store.rebuildIndex()
        let after = [
            try await store.search("普通卡甲", limit: 3).map(\.documentID),
            try await store.search("普通卡乙", limit: 3).map(\.documentID),
        ]
        XCTAssertEqual(after, before)
        let firstText = try String(contentsOf: memoryURL().appendingPathComponent(first), encoding: .utf8)
        let secondText = try String(contentsOf: memoryURL().appendingPathComponent(second), encoding: .utf8)
        XCTAssertFalse(firstText.contains("proposal_status"))
        XCTAssertFalse(secondText.contains("proposal_status"))

        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-ordinary", text: "不要误伤", at: when))
        let bad = """
        {"summary": null, "cards": [], "proposals": [
          {"op": "supersede", "targetDocumentID": "\(first)", "replacementDocumentID": "\(second)", "reason": "冒充候选"}
        ], "journal": null}
        """
        let engine = consolidator(store: store, llm: ScriptedLLM { _ in bad }, enabled: true, ready: true)
        do {
            _ = try await engine.runNow()
            XCTFail("把普通卡当成替换候选应该拒绝")
        } catch let error as SleepConsolidationError {
            XCTAssertEqual(error, .malformedPlan)
        }
        let mark = try await store.distillationWatermark()
        XCTAssertNil(mark)
        let still = try await store.hasPendingConsolidationJob()
        XCTAssertFalse(still)
        let quiet = consolidator(store: store, llm: ScriptedLLM { _ in Self.quietPlan() }, enabled: true, ready: true)
        let done = try await quiet.runNow()
        guard case .completed = done else {
            XCTFail("拒绝冒充候选后，后面的对话应该还能整理")
            return
        }
        let stillThere = try await store.search("普通卡甲", limit: 3)
        XCTAssertEqual(stillThere.map(\.documentID), [first])
    }

    private func consolidator(store: MarkdownMemoryStore, llm: ScriptedLLM, enabled: Bool, ready: Bool) -> SleepConsolidator {
        SleepConsolidator(
            store: store,
            client: llm,
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: enabled, journal: false, localOnly: false),
            conditions: FixedConsolidationCondition(ready: ready),
            legacyMode: true
        )
    }

    private func policy(enabled: Bool, journal: Bool, localOnly: Bool) -> SleepConsolidationPolicy {
        SleepConsolidationPolicy(
            isEnabled: enabled,
            localOllamaOnly: localOnly,
            writeDailyJournal: journal,
            highConfidenceThreshold: 0.8,
            idleThreshold: 600
        )
    }

    private static func quietPlan() -> String {
        #"{"summary": null, "cards": [], "proposals": [], "journal": null}"#
    }

    private static func cardPlan(title: String, body: String, confidence: Double, category: String = "thoughts") -> String {
        """
        {"summary": null, "cards": [{"category": "\(category)", "title": "\(title)", "body": "\(body)", "confidence": \(confidence)}], "proposals": [], "journal": null}
        """
    }

    private func turn(session: String, id: String, text: String, at date: Date) -> ConversationTurn {
        ConversationTurn(
            sessionID: session,
            user: ConversationMessage(id: id, text: text, timestamp: date),
            assistant: ConversationMessage(id: "\(id)-a", text: "好", timestamp: date.addingTimeInterval(0.001))
        )
    }

    private func makeStore() throws -> MarkdownMemoryStore {
        try MarkdownMemoryStore(
            memoryDirectory: memoryURL(),
            runtimeDirectory: root.appendingPathComponent("Runtime"),
            now: { Date(timeIntervalSince1970: 1_796_000_000) },
            calendar: utcCalendar()
        )
    }

    private func memoryURL() -> URL {
        root.appendingPathComponent("Memory", isDirectory: true)
    }

    private func stamp() -> Date {
        Date(timeIntervalSince1970: 1_796_000_000)
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func dayString(_ date: Date) -> String {
        let parts = utcCalendar().dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func memoryFiles(under relative: String) throws -> [URL] {
        let folder = memoryURL().appendingPathComponent(relative)
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
    }

    private func journalFiles() throws -> [URL] {
        let folder = memoryURL().appendingPathComponent("journal")
        let names = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return names.filter { $0.pathExtension == "md" }
    }

    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func fileText(containing needle: String) throws -> String {
        for url in try memoryFiles(under: "memories") {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains(needle) { return text }
        }
        XCTFail("找不到包含 \(needle) 的记忆文件")
        return ""
    }

    private func searchSnapshot(_ store: MarkdownMemoryStore, _ queries: [String]) async throws -> [[String]] {
        var rows: [[String]] = []
        for query in queries {
            let hits = try await store.search(query, limit: 5)
            rows.append(hits.map { "\($0.documentID)|\($0.kind.rawValue)|\($0.title)|\($0.excerpt)" })
        }
        return rows
    }
}

private actor AutomaticRunState: SystemConsolidationConditionProvider {
    private var pluggedIn = true
    private(set) var enabled = true

    func allowsAutomaticRun(idleThreshold: TimeInterval) async -> Bool { pluggedIn }

    func interrupt(losePower: Bool) {
        if losePower {
            pluggedIn = false
        } else {
            enabled = false
        }
    }
}

private final class Hold: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false

    func open() {
        lock.lock()
        opened = true
        lock.unlock()
    }

    private var didStart = false

    func isOpen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    var started: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didStart
    }

    func markStarted() {
        lock.lock()
        didStart = true
        lock.unlock()
    }

    func wait() async {
        markStarted()
        while !isOpen() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private final class URLBox: @unchecked Sendable {
    var value: URL?
}

private final class DataBox: @unchecked Sendable {
    var value: Data?
}

private final class CallCount: @unchecked Sendable {
    var value = 0
}

private struct TransientWriteFailure: Error {}

private final class FailGate: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    private let failAt: Int

    init(failAt: Int) {
        self.failAt = failAt
    }

    func check() throws {
        lock.lock()
        seen += 1
        let hit = seen == failAt
        lock.unlock()
        if hit { throw TransientWriteFailure() }
    }
}

private final class SSETransport: @unchecked Sendable {
    var body: String
    var seen: URLBox?
    var captured: DataBox?
    init(body: String, seen: URLBox? = nil, captured: DataBox? = nil) {
        self.body = body
        self.seen = seen
        self.captured = captured
    }

    var transport: LLMTransport {
        let body = body
        let seen = seen
        let captured = captured
        return LLMTransport { request in
            seen?.value = request.url
            captured?.value = request.httpBody
            let escaped = body
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            let payload = "data: {\"choices\":[{\"delta\":{\"content\":\"\(escaped)\"}}]}\n\ndata: [DONE]\n"
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data(payload.utf8))
                continuation.finish()
            }
            return LLMTransportResponse(statusCode: 200, body: stream)
        }
    }
}

private final class ScriptedLLM: LLMClientProtocol, @unchecked Sendable {
    var calls = 0
    var prompts: [String] = []
    private let body: @Sendable (String) async throws -> String

    init(_ body: @escaping @Sendable (String) async throws -> String) {
        self.body = body
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        calls += 1
        let prompt = request.messages.map { message in
            switch message {
            case .user(let text): return text
            case .system(let text): return text
            default: return ""
            }
        }.joined(separator: "\n")
        prompts.append(prompt)
        let body = self.body
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let text = try await body(prompt)
                    continuation.yield(.reasoning("思考过程"))
                    continuation.yield(.text(text))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func testConnection() async throws {}

    func detectLocalOllama() async throws -> URL? { nil }
}
