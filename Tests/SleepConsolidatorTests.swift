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

    func testLocalOllamaOnlyRejectsRemoteAndAllowsLoopback() async throws {
        let store = try makeStore()
        let llm = ScriptedLLM { _ in Self.quietPlan() }
        let factoryCalls = Count()
        let remote = SleepConsolidator(
            store: store,
            client: llm,
            endpoint: URL(string: "https://api.openai.com/v1")!,
            policy: policy(enabled: true, journal: false, localOnly: true),
            conditions: FixedConsolidationCondition(ready: true),
            localClientFactory: {
                factoryCalls.value += 1
                return llm
            }
        )
        let rejected = try await remote.runNow()
        XCTAssertEqual(rejected, .rejectedRemoteEndpoint)
        XCTAssertEqual(llm.calls, 0)
        XCTAssertEqual(factoryCalls.value, 0)

        let session = try await store.rotateSessionIfIdle(at: stamp(), idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-local", text: "只在本机整理", at: stamp()))
        let local = SleepConsolidator(
            store: store,
            client: ScriptedLLM { _ in
                XCTFail("不应该使用远端客户端")
                return Self.quietPlan()
            },
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: true, journal: false, localOnly: true),
            conditions: FixedConsolidationCondition(ready: true),
            localClientFactory: {
                factoryCalls.value += 1
                return llm
            }
        )
        let done = try await local.runNow()
        guard case .completed = done else {
            XCTFail("本机地址应该允许整理")
            return
        }
        XCTAssertEqual(factoryCalls.value, 1)
        XCTAssertEqual(llm.calls, 1)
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
                {"op": "merge", "targetDocumentID": "\(noteID)", "replacementDocumentID": "\(cardID)", "reason": "合并"},
                {"op": "supersede", "targetDocumentID": "\(cardID)", "replacementDocumentID": "\(cardID)", "reason": "低把握取代"}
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
            policy: policy(enabled: true, journal: true, localOnly: true),
            conditions: FixedConsolidationCondition(ready: true)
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
            policy: policy(enabled: true, journal: true, localOnly: true),
            conditions: FixedConsolidationCondition(ready: true)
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
            policy: policy(enabled: true, journal: true, localOnly: true),
            conditions: FixedConsolidationCondition(ready: true)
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

    private func consolidator(store: MarkdownMemoryStore, llm: ScriptedLLM, enabled: Bool, ready: Bool) -> SleepConsolidator {
        SleepConsolidator(
            store: store,
            client: llm,
            endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
            policy: policy(enabled: enabled, journal: false, localOnly: true),
            conditions: FixedConsolidationCondition(ready: ready)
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

    private func journalFiles() throws -> [URL] {
        let folder = memoryURL().appendingPathComponent("journal")
        let names = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return names.filter { $0.pathExtension == "md" }
    }
}

private final class Count: @unchecked Sendable {
    var value = 0
}

private final class Hold: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false

    func open() {
        lock.lock()
        opened = true
        lock.unlock()
    }

    func isOpen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    func wait() async {
        while !isOpen() {
            try? await Task.sleep(nanoseconds: 10_000_000)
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
