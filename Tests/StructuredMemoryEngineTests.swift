import Foundation
import XCTest
@testable import PixelPet

final class StructuredMemoryEngineTests: XCTestCase {
    private var root: URL!
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pixelpet-three-lanes-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func testAboutEditsConflictAndThreeLanesStaySearchableAfterRebuildAndReopen() async throws {
        let store = try makeStore()
        let original = try await store.upsertAboutMe(AboutMeEntry(text: "习惯用深色主题", category: .preference, updatedAt: date))
        var edited = original
        edited.text = "现在喜欢浅色主题"
        let saved = try await store.updateAboutMe(edited, expectedHash: original.versionHash)
        XCTAssertNotEqual(saved.versionHash, original.versionHash)
        await expectConflict { _ = try await store.updateAboutMe(original, expectedHash: original.versionHash) }

        let todo = try await store.addTodo(title: "周五提交季度报告", dueAt: date, createdAt: date)
        let card = try await store.addReviewCard(topic: "归并排序", question: "时间复杂度？", answer: "分治合并", at: date)
        try await store.rebuildIndex()
        let reopened = try makeStore()
        for (query, id) in [("浅色主题", original.id), ("季度报告", todo.id), ("归并排序", card.id)] {
            let hits = try await reopened.search(query, limit: 10)
            XCTAssertTrue(hits.contains { $0.documentID.hasSuffix("#" + id) }, query)
        }
        let stale = try await reopened.search("深色主题", limit: 10)
        XCTAssertFalse(stale.contains { $0.documentID.hasSuffix("#" + original.id) && $0.excerpt.contains("深色") })
        try await reopened.deleteAboutMe(id: saved.id, expectedHash: saved.versionHash)
        try await reopened.deleteTodo(id: todo.id, expectedHash: todo.versionHash)
        try await reopened.deleteReviewCard(id: card.id, expectedHash: card.versionHash)
        let deleted = try await reopened.search("季度报告", limit: 10)
        XCTAssertTrue(deleted.isEmpty)
    }

    func testTodoRemindersCompletionMatchingAndEditVersion() async throws {
        let store = try makeStore()
        let todo = try await store.addTodo(title: "提交周报", dueAt: date, createdAt: date)
        let future = try await store.addTodo(title: "提交月报", dueAt: date.addingTimeInterval(3600), createdAt: date)
        _ = try await store.addTodo(title: "买猫粮", createdAt: date)
        let due = try await store.dueItems(at: date)
        XCTAssertEqual(due.map(\.id), [todo.id])
        let ambiguous = try await store.markCompleted(matchingText: "提交")
        XCTAssertNil(ambiguous)
        let premature = try await store.markReminded(id: future.id, at: date)
        XCTAssertNil(premature.remindedAt)
        let reminded = try await store.markReminded(id: todo.id, at: date)
        XCTAssertEqual(reminded.remindedAt, date)
        let noDue = try await store.dueItems(at: date)
        XCTAssertTrue(noDue.isEmpty)
        await expectConflict { _ = try await store.updateTodo(todo, expectedHash: todo.versionHash) }
        let completed = try await store.markCompleted(matchingText: "周报")
        XCTAssertEqual(completed?.id, todo.id)
        XCTAssertTrue(completed?.isCompleted == true)
        let reopened = try await store.toggleComplete(id: todo.id)
        XCTAssertFalse(reopened.isCompleted)
        XCTAssertNil(reopened.remindedAt)
    }

    func testReviewScheduleDeduplicationMasteredAndEditVersion() async throws {
        let store = try makeStore()
        let card = try await store.addReviewCard(topic: "索引", question: "有什么用？", answer: "加速检索", at: date)
        let duplicate = try await store.addReviewCard(topic: " 索引 ", question: "有什么用?", answer: "少扫描", at: date)
        XCTAssertEqual(card.id, duplicate.id)
        let early = try await store.dueCards(at: date, limit: 10)
        XCTAssertTrue(early.isEmpty)
        let calendar = Calendar.current
        var expected = date
        var current = card
        for (stage, interval) in [1, 3, 7].enumerated() {
            expected = try XCTUnwrap(calendar.date(byAdding: .day, value: interval, to: expected))
            XCTAssertEqual(current.nextReviewAt, expected)
            let due = try await store.dueCards(at: expected, limit: 1)
            XCTAssertEqual(due.map(\.id), [card.id])
            current = try await store.recordReviewed(id: card.id, at: expected)
            XCTAssertEqual(current.stage, stage + 1)
        }
        XCTAssertTrue(current.mastered)
        await expectConflict { _ = try await store.updateReviewCard(card, expectedHash: card.versionHash) }
        let other = try await store.addReviewCard(topic: "全文检索", question: "举例？", answer: "双列分词", at: date)
        let mastered = try await store.markMastered(matchingTopic: "全文检索")
        XCTAssertEqual(mastered?.id, other.id)
        let remaining = try await store.dueCards(at: expected, limit: 10)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testStructuredExternalSyncAndSymbolicLinkRefusal() async throws {
        let store = try makeStore()
        let entry = try await store.upsertAboutMe(AboutMeEntry(text: "原本喜欢绿茶", category: .preference, updatedAt: date))
        let path = memoryURL.appendingPathComponent("about-me.json")
        let original = try String(contentsOf: path, encoding: .utf8)
        try original.replacingOccurrences(of: "原本喜欢绿茶", with: "现在喜欢普洱茶")
            .write(to: path, atomically: true, encoding: .utf8)
        try await store.syncExternalChange(at: path)
        let hits = try await store.search("普洱茶", limit: 4)
        XCTAssertEqual(hits.first?.documentID, "about-me.json#" + entry.id)

        let outside = root.appendingPathComponent("outside.json")
        try "外部内容".write(to: outside, atomically: true, encoding: .utf8)
        let todoPath = memoryURL.appendingPathComponent("todos.json")
        try FileManager.default.createSymbolicLink(at: todoPath, withDestinationURL: outside)
        do {
            _ = try await store.addTodo(title: "不允许跟随链接")
            XCTFail("不能透过符号链接读写三栏")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .pathEscape)
        }
        try await store.clearAllMemories()
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "外部内容")
    }

    func testDamagedLaneReopensWithoutStaleIndexAndClearRestoresAllLanes() async throws {
        let store = try makeStore()
        let prior = try await store.upsertAboutMe(AboutMeEntry(text: "爱喝茉莉花茶", category: .preference, updatedAt: date))
        let path = memoryURL.appendingPathComponent("about-me.json")
        let damaged = Data(#"{"entries":["#.utf8)
        try damaged.write(to: path)
        let reopened = try makeStore()
        let errors = await reopened.structuredMemoryReadErrors()
        XCTAssertEqual(Set(errors.keys), [.about])
        XCTAssertTrue(errors[.about]?.contains("about-me.json") == true)
        let hits = try await reopened.search("茉莉花茶", limit: 10)
        XCTAssertTrue(hits.isEmpty)
        do {
            _ = try await reopened.upsertAboutMe(prior)
            XCTFail("写入不能覆盖损坏的原文件")
        } catch is DecodingError {
            XCTAssertEqual(try Data(contentsOf: path), damaged)
        }

        let todo = try await reopened.addTodo(title: "买花", dueAt: date, createdAt: date)
        let card = try await reopened.addReviewCard(topic: "归并排序", question: "用了什么？", answer: "分治", at: date)
        let todos = try await reopened.listTodos()
        let cards = try await reopened.listReviewCards()
        XCTAssertEqual(todos, [todo])
        XCTAssertEqual(cards, [card])
        try await reopened.rebuildIndex()
        let rebuiltErrors = await reopened.structuredMemoryReadErrors()
        XCTAssertEqual(rebuiltErrors, errors)
        XCTAssertEqual(try Data(contentsOf: path), damaged)

        try await reopened.clearAllMemories()
        let recoveredErrors = await reopened.structuredMemoryReadErrors()
        let clearedAbout = try await reopened.listAboutMe()
        let clearedTodos = try await reopened.listTodos()
        let clearedCards = try await reopened.listReviewCards()
        XCTAssertTrue(recoveredErrors.isEmpty && clearedAbout.isEmpty && clearedTodos.isEmpty && clearedCards.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        let recovered = try await reopened.upsertAboutMe(prior)
        XCTAssertEqual(recovered, prior)
    }

    func testExternalLaneRepairRefreshesItsReadStatusAndIndex() async throws {
        let store = try makeStore()
        _ = try await store.addTodo(title: "领取新证件", createdAt: date)
        let path = memoryURL.appendingPathComponent("todos.json")
        let valid = try Data(contentsOf: path)
        try Data("[".utf8).write(to: path)
        try await store.syncExternalChange(at: path)
        let errors = await store.structuredMemoryReadErrors()
        let stale = try await store.search("领取新证件", limit: 10)
        XCTAssertNotNil(errors[.todo])
        XCTAssertTrue(stale.isEmpty)
        try valid.write(to: path)
        try await store.syncExternalChange(at: path)
        let repaired = await store.structuredMemoryReadErrors()
        let hits = try await store.search("领取新证件", limit: 10)
        XCTAssertTrue(repaired.isEmpty)
        XCTAssertEqual(hits.count, 1)
    }

    func testOrdinaryHashConflictAndGenerationGuards() async throws {
        let store = try makeStore()
        let card = try await store.createQuickMemoryCard(from: "原来的记忆")
        let hash = try await store.documentVersionHash(id: card)
        try await store.updateDocumentMarkdown(id: card, markdown: "新编辑", expectedHash: hash)
        await expectConflict { try await store.updateDocumentMarkdown(id: card, markdown: "过期编辑", expectedHash: hash) }
        let saved = try await store.documentMarkdown(id: card)
        XCTAssertEqual(saved, "新编辑")

        let generation = try await store.clearGeneration()
        try await store.clearAllMemories()
        let current = try await store.clearGeneration()
        XCTAssertEqual(current, generation + 1)
        let turn = makeTurn(id: "late", text: "迟到的回复")
        await expectCleared { try await store.recordTurn(turn, expectedClearGeneration: generation) }
        await expectCleared { _ = try await store.createQuickMemoryCard(from: "迟到的快捷记忆", expectedClearGeneration: generation) }
        await expectCleared { _ = try await store.addTodo(TodoItem(title: "迟到的待办"), expectedClearGeneration: generation) }
        let hits = try await store.search("迟到", limit: 10)
        XCTAssertTrue(hits.isEmpty)
    }

    func testClearDuringModelStreamDoesNotWriteLateReplyOrCapture() async throws {
        let store = try makeStore()
        let (body, writer) = AsyncThrowingStream<LLMOutputChunk, Error>.makeStream()
        let (started, trigger) = AsyncStream<Void>.makeStream()
        let llm = MockLLM { _ in
            trigger.yield(())
            trigger.finish()
            return body
        }
        let engine = ChatOrchestrator(llm: llm, router: IntentRouter(), memory: store)
        let now = date
        let task = Task { try await Self.visible(engine.reply(to: "记住：明天要交报告", now: now)) }
        for await _ in started { break }
        try await store.clearAllMemories()
        writer.yield(.text(#"好的<!--PET_MEMORY:{"todos":[{"title":"交报告"}]}-->"#))
        writer.finish()
        let visible = try await task.value
        XCTAssertEqual(visible, "好的")
        let todos = try await store.listTodos()
        let turns = try await store.turnsPendingConsolidation()
        let hits = try await store.search("交报告", limit: 10)
        XCTAssertTrue(todos.isEmpty && turns.isEmpty && hits.isEmpty)
    }

    func testEveryMarkerBoundaryStreamsCleanTextAndMalformedPayloadNeverLeaks() {
        let marker = #"<!--PET_MEMORY:{"todos":[{"title":"周末买猫粮"}]}-->"#
        for split in marker.indices {
            var filter = MemoryCaptureFilter()
            let first = filter.consume("收到" + marker[..<split])
            let second = filter.consume(String(marker[split...]) + "啦")
            XCTAssertEqual(first + second + filter.finish(), "收到啦")
            XCTAssertNotNil(MemoryCapture(filter.captured))
        }
        var filter = MemoryCaptureFilter()
        XCTAssertEqual(filter.consume("看这里<!--PET_MEMORY:{ malformed"), "看这里")
        XCTAssertEqual(filter.consume("!-->"), "")
        XCTAssertNil(MemoryCapture(filter.captured))
        XCTAssertEqual(filter.consume("还有"), "")
        XCTAssertEqual(filter.finish(), "")

        var truncated = MemoryCaptureFilter()
        XCTAssertEqual(truncated.consume("还有<!--PET_MEMORY:未结束"), "还有")
        XCTAssertEqual(truncated.finish(), "")

        var oversized = MemoryCaptureFilter()
        XCTAssertEqual(oversized.consume("开头<!--PET_MEMORY:" + String(repeating: "x", count: 33 * 1024)), "开头")
        XCTAssertEqual(oversized.consume("-->结尾"), "")
        XCTAssertEqual(oversized.finish(), "")
        XCTAssertNil(oversized.captured)

        var quoted = MemoryCaptureFilter()
        XCTAssertEqual(quoted.consume(#"答复<!--PET_MEMORY:{"aboutNotes":[{"text":"喜欢符号 --> 和 \" 引号","category":"style"}]}-->结束"#), "答复结束")
        XCTAssertNotNil(MemoryCapture(quoted.captured))
    }

    func testUnclosedJSONQuoteAcrossChunksDiscardsTheAmbiguousSuffix() {
        var filter = MemoryCaptureFilter()
        XCTAssertEqual(filter.consume("前文<!--PET_ME"), "前文")
        XCTAssertEqual(filter.consume(#"MORY:{"todos":[{"title":"不会写入-"#), "")
        XCTAssertEqual(filter.consume("->后"), "")
        XCTAssertEqual(filter.consume("文"), "")
        XCTAssertEqual(filter.finish(), "")
        XCTAssertNil(filter.captured)
    }

    func testTruncatedMarkerWithDelimiterInsideJSONStringNeverReachesChatOrMemory() async throws {
        let store = try makeStore()
        let log = CaptureLog()
        let mock = MockLLM { _ in
            Self.stream([
                "好呀<!--PET_ME",
                #"MORY:{"todos":[{"title":"先看 -"#,
                #"-> 再看截断的待办","dueISO8601":"2027-02-01T15:00:00+08:00"}],"#,
                #""aboutNotes":[{"text":"未完成"#,
            ])
        }
        let engine = ChatOrchestrator(llm: mock, router: IntentRouter(), memory: store)
        let reply = try await Self.visible(engine.reply(to: "明天要做一件事", now: date, onMemoryCapture: log.append))
        XCTAssertEqual(reply, "好呀")
        let todos = try await store.listTodos()
        let about = try await store.listAboutMe()
        let turns = try await store.turnsPendingConsolidation()
        XCTAssertTrue(todos.isEmpty && about.isEmpty && log.notices.isEmpty)
        XCTAssertEqual(turns.map(\.turn.assistant.text), ["好呀"])
        let leaked = try await store.search("dueISO8601", limit: 10)
        XCTAssertTrue(leaked.isEmpty)
    }

    func testOneReplyCapturesTodoAndStyleAndIncognitoSuppressesAllWrites() async throws {
        let store = try makeStore()
        let log = CaptureLog()
        let mock = MockLLM { _ in
            Self.stream([
                "好呀，记住啦！<!-", #"-PET_MEMORY:{"todos":[{"title":"交周报","dueISO8601":"2027-02-01T15:00:00+08:00"}],"#,
                #""aboutNotes":[{"text":"喜欢通俗解释","category":"style"}]}-->"#,
            ])
        }
        let engine = ChatOrchestrator(llm: mock, router: IntentRouter(), memory: store)
        let result = try await Self.visible(engine.reply(to: "明天下午交周报，解释通俗点", now: date, onMemoryCapture: log.append))
        XCTAssertEqual(result, "好呀，记住啦！")
        let todos = try await store.listTodos()
        let about = try await store.listAboutMe()
        let turns = try await store.turnsPendingConsolidation()
        XCTAssertEqual(todos.map(\.title), ["交周报"])
        XCTAssertEqual(todos.first?.dueAt, ISO8601DateFormatter().date(from: "2027-02-01T07:00:00Z"))
        XCTAssertEqual(about.map(\.text), ["喜欢通俗解释"])
        XCTAssertEqual(turns.map(\.turn.assistant.text), [result])
        XCTAssertEqual(log.notices.map(\.kind), [.todo, .aboutMe])
        XCTAssertEqual(mock.requests.count, 1)
        guard case .system(let prompt) = try XCTUnwrap(mock.requests.first?.messages.first) else { return XCTFail() }
        XCTAssertTrue(prompt.contains("热情、开朗") && prompt.contains("PET_MEMORY"))

        try await store.clearAllMemories()
        let incognito = try await Self.visible(engine.reply(to: "明天交周报", incognito: true, now: date, onMemoryCapture: log.append))
        XCTAssertEqual(incognito, result)
        let afterTodos = try await store.listTodos()
        let afterAbout = try await store.listAboutMe()
        let afterTurns = try await store.turnsPendingConsolidation()
        XCTAssertTrue(afterTodos.isEmpty && afterAbout.isEmpty && afterTurns.isEmpty)
        XCTAssertEqual(log.notices.count, 2)
        guard case .system(let privatePrompt) = try XCTUnwrap(mock.requests.last?.messages.first) else { return XCTFail() }
        XCTAssertFalse(privatePrompt.contains("PET_MEMORY"))
    }

    func testCaptureUsesLearningSignalsAndHandlesCompletionAndMastery() async throws {
        let store = try makeStore()
        let mock = MockLLM { request in
            guard case .user(let input) = request.messages.last else { return Self.stream([]) }
            if input.contains("做完了") {
                return Self.stream([#"真棒<!--PET_MEMORY:{"completedTodos":["交报告"]}-->"#])
            }
            if input.contains("早会了") {
                return Self.stream([#"厉害<!--PET_MEMORY:{"masteredTopics":["归并排序"]}-->"#])
            }
            if input.contains("是什么") {
                return Self.stream(["归并排序用分治法"])
            }
            if input.contains("天气") {
                return Self.stream(["晴天"])
            }
            return Self.stream([#"归并排序用分治法<!--PET_MEMORY:{"reviewCards":[{"topic":"归并排序","question":"什么思想？","answer":"分治"}]}-->"#])
        }
        let engine = ChatOrchestrator(llm: mock, router: IntentRouter(), memory: store)
        _ = try await store.addTodo(title: "交报告")
        _ = try await Self.visible(engine.reply(to: "归并排序是什么？", now: date))
        _ = try await Self.visible(engine.reply(to: "天气怎么样？懂了", now: date.addingTimeInterval(1)))
        let before = try await store.listReviewCards()
        XCTAssertTrue(before.isEmpty)
        _ = try await Self.visible(engine.reply(to: "归并排序能举个例子吗？", now: date.addingTimeInterval(2)))
        let learned = try await store.listReviewCards()
        XCTAssertEqual(learned.map(\.topic), ["归并排序"])
        _ = try await Self.visible(engine.reply(to: "归并排序我早会了", now: date.addingTimeInterval(3)))
        _ = try await Self.visible(engine.reply(to: "报告做完了", now: date.addingTimeInterval(4)))
        let cards = try await store.listReviewCards()
        let todos = try await store.listTodos()
        XCTAssertEqual(cards.first?.mastered, true)
        XCTAssertEqual(todos.first?.isCompleted, true)
        XCTAssertEqual(mock.requests.count, 5)
    }

    func testRepeatedStudyAcrossSessionsAndNegativeCompletion() async throws {
        let store = try makeStore()
        let todo = try await store.addTodo(title: "交报告")
        let mock = MockLLM { request in
            guard case .user(let text) = request.messages.last, text.contains("怎么用") else {
                return Self.stream(["可以用二分查找"])
            }
            return Self.stream([
                #"好的<!--PET_MEMORY:{"completedTodos":["交报告"],"reviewCards":[{"topic":"二分查找","question":"需要什么条件？","answer":"单调"}]}-->"#,
            ])
        }
        let engine = ChatOrchestrator(llm: mock, router: IntentRouter(), memory: store)
        _ = try await Self.visible(engine.reply(to: "二分查找是什么？", now: date))
        let before = try await store.listReviewCards()
        XCTAssertTrue(before.isEmpty)
        _ = try await Self.visible(engine.reply(to: "我还没做完。二分查找怎么用？", now: date.addingTimeInterval(86_400)))
        let after = try await store.listReviewCards()
        let todos = try await store.listTodos()
        XCTAssertEqual(after.map(\.topic), ["二分查找"])
        XCTAssertEqual(todos.first { $0.id == todo.id }?.isCompleted, false)
    }

    func testReviewCardMatchesRAGAcronymAcrossSessionsAndFollowUps() async throws {
        let store = try makeStore()
        let mock = MockLLM { request in
            guard case .user(let input) = request.messages.last, !input.contains("是什么") else {
                return Self.stream(["RAG 会先检索资料，再把资料交给模型。"])
            }
            return Self.stream([
                #"可以<!--PET_MEMORY:{"reviewCards":[{"topic":"检索增强生成（RAG）","question":"RAG 先做什么？","answer":"从外部知识库检索相关资料。"}]}-->"#,
            ])
        }
        let engine = ChatOrchestrator(llm: mock, router: IntentRouter(), memory: store)
        _ = try await Self.visible(engine.reply(to: "rag 是什么", now: date))
        let nextDay = date.addingTimeInterval(86_400)
        _ = try await Self.visible(engine.reply(to: "rag 的适用场景", now: nextDay))
        let afterRepeatedTopic = try await store.listReviewCards()
        XCTAssertEqual(afterRepeatedTopic.count, 1)
        _ = try await Self.visible(engine.reply(to: "展开说", now: nextDay.addingTimeInterval(10)))
        let cards = try await store.listReviewCards()
        XCTAssertEqual(cards.map(\.topic), ["检索增强生成（RAG）"])
        XCTAssertEqual(cards.map(\.answer), ["从外部知识库检索相关资料。"])
        XCTAssertEqual(mock.requests.count, 3)
    }

    func testModelCanSaveAnUnqualifiedFollowUpAndKeepsDifferentQuestions() async throws {
        let store = try makeStore()
        let mock = MockLLM { request in
            guard case .user("接着聊") = request.messages.last, request.messages.contains(.user("什么是智能体")) else {
                return Self.stream(["智能体可以规划并调用工具。"])
            }
            return Self.stream([
                #"可以<!--PET_MEMORY:{"reviewCards":[{"topic":"智能体（Agent）","question":"智能体如何行动？","answer":"规划后调用工具。"},{"topic":"AI Agent","aliases":["智能体"],"question":"智能体如何行动?","answer":"规划后调用工具。"},{"topic":"智能体","question":"如何限制智能体的权限？","answer":"按任务授予最小权限。"}]}-->"#,
            ])
        }
        let engine = ChatOrchestrator(llm: mock, router: IntentRouter(), memory: store)
        _ = try await Self.visible(engine.reply(to: "什么是智能体", now: date))
        _ = try await Self.visible(engine.reply(to: "接着聊", now: date.addingTimeInterval(1)))
        let cards = try await store.listReviewCards()
        XCTAssertEqual(cards.map(\.question), ["智能体如何行动？", "如何限制智能体的权限？"])
        XCTAssertEqual(mock.requests.count, 2)
    }

    func testSleepConsolidationBackfillsMergesPreservesProgressAndUndoesBothLanes() async throws {
        let store = try makeStore()
        let first = try await store.addReviewCard(topic: "RAG", question: "RAG 做什么？", answer: "先检索后生成", at: date)
        let second = try await store.addReviewCard(topic: "检索增强生成", question: "什么是检索增强生成？", answer: "先检索后生成", at: date)
        let progressed = try await store.recordReviewed(id: second.id, at: second.nextReviewAt)
        let distinct = try await store.addReviewCard(topic: "RAG", question: "它和微调有何区别？", answer: "RAG 检索资料", at: date)
        try await store.recordTurn(makeTurn(id: "study-agent", text: "懂了，智能体可以调用工具"))
        let body = """
        {
          "upserts":[{"text":"喜欢学新概念","category":"preference"}],"removeIDs":[],
          "reviewAdditions":[
            {"topic":"智能体","question":"智能体能做什么？","answer":"调用工具","sourceTurnIDs":["study-agent"]},
            {"topic":"不相关","question":"不应入库？","answer":"无来源","sourceTurnIDs":["unknown"]}
          ],
          "reviewMerges":[
            {"firstID":"\(first.id)","secondID":"\(second.id)","confidence":"high"},
            {"firstID":"\(second.id)","secondID":"\(distinct.id)","confidence":"low"}
          ]
        }
        """
        let model = MockLLM { _ in Self.stream([body]) }
        let engine = makeEngine(store: store, mock: model)
        guard case .completed(let report) = try await engine.runNow() else {
            return XCTFail("应该同时整理记忆和复习卡")
        }
        XCTAssertEqual(report.aboutEntriesWritten, 1)
        XCTAssertEqual(report.reviewCardsAdded, 1)
        XCTAssertEqual(report.reviewCardsMerged, 1)
        XCTAssertEqual(model.requests.count, 1)
        let cards = try await store.listReviewCards()
        XCTAssertEqual(cards.map(\.topic), ["检索增强生成", "RAG", "智能体"])
        XCTAssertEqual(cards.first?.id, progressed.id)
        XCTAssertEqual(cards.first?.stage, progressed.stage)
        XCTAssertEqual(cards.first?.nextReviewAt, progressed.nextReviewAt)
        XCTAssertEqual(cards.first?.aliases, ["RAG"])

        let restarted = try makeStore()
        let undone = try await restarted.undoLastConsolidation()
        XCTAssertTrue(undone)
        let restored = try await restarted.listReviewCards()
        XCTAssertEqual(restored, [first, progressed, distinct])
        let about = try await restarted.listAboutMe()
        XCTAssertTrue(about.isEmpty)
    }

    func testReviewMergeSkipsACardReviewedWhileModelWasRunning() async throws {
        let store = try makeStore()
        let a = try await store.addReviewCard(topic: "RAG", question: "定义是什么？", answer: "先检索后生成", at: date)
        let b = try await store.addReviewCard(topic: "检索增强生成", question: "是什么？", answer: "先检索后生成", at: date)
        try await store.recordTurn(makeTurn(id: "race", text: "我懂了 RAG"))
        let body = """
        {"upserts":[],"removeIDs":[],"reviewMerges":[{"firstID":"\(a.id)","secondID":"\(b.id)","confidence":"high"}]}
        """
        let engine = makeEngine(store: store, mock: MockLLM { _ in Self.stream([body]) })
        engine.onBeforeMutation = {
            _ = try await store.recordReviewed(id: a.id, at: a.nextReviewAt)
        }
        guard case .completed(let report) = try await engine.runNow() else { return XCTFail() }
        XCTAssertEqual(report.reviewCardsMerged, 0)
        let cards = try await store.listReviewCards()
        XCTAssertEqual(cards.count, 2)
        XCTAssertEqual(cards.first?.stage, 1)
    }

    func testHighConfidenceCannotMergeDefinitionAndComparison() async throws {
        let store = try makeStore()
        let definition = try await store.addReviewCard(topic: "RAG", question: "RAG 的定义是什么？", answer: "先检索后生成", at: date)
        let comparison = try await store.addReviewCard(topic: "RAG", question: "RAG 与微调的区别？", answer: "先检索后生成", at: date)
        try await store.recordTurn(makeTurn(id: "different-questions", text: "学习 RAG 和微调"))
        let body = """
        {"upserts":[],"removeIDs":[],"reviewMerges":[{"firstID":"\(definition.id)","secondID":"\(comparison.id)","confidence":"high"}]}
        """
        let engine = makeEngine(store: store, mock: MockLLM { _ in Self.stream([body]) })
        guard case .completed(let report) = try await engine.runNow() else { return XCTFail() }
        XCTAssertEqual(report.reviewCardsMerged, 0)
        let cards = try await store.listReviewCards()
        XCTAssertEqual(cards, [definition, comparison])
    }

    func testHighConfidenceCannotMergeDifferentTopicsSharingBroadAlias() async throws {
        let store = try makeStore()
        let vector = try await store.insertReviewCard(
            topic: "向量数据库", question: "什么是向量数据库？", answer: "按向量相似度检索",
            at: date, expectedClearGeneration: nil, aliases: ["数据库"]
        )
        let relational = try await store.insertReviewCard(
            topic: "关系数据库", question: "什么是关系数据库？", answer: "按关系表存储和查询",
            at: date, expectedClearGeneration: nil, aliases: ["数据库"]
        )
        let first = try XCTUnwrap(vector)
        let second = try XCTUnwrap(relational)
        try await store.recordTurn(makeTurn(id: "database-topics", text: "学习向量数据库和关系数据库"))
        let body = """
        {"upserts":[],"removeIDs":[],"reviewMerges":[{"firstID":"\(first.id)","secondID":"\(second.id)","confidence":"high"}]}
        """
        let engine = makeEngine(store: store, mock: MockLLM { _ in Self.stream([body]) })
        guard case .completed(let report) = try await engine.runNow() else { return XCTFail() }
        XCTAssertEqual(report.reviewCardsMerged, 0)
        let cards = try await store.listReviewCards()
        XCTAssertEqual(cards, [first, second])
    }

    func testUndoRestoresFirstSnapshotAfterRetryOfSameBatch() async throws {
        try await assertUndoRestoresFirstSnapshot(appendTurn: false)
    }

    func testUndoRestoresFirstSnapshotAfterRetryWithNewTurn() async throws {
        try await assertUndoRestoresFirstSnapshot(appendTurn: true)
    }

    func testRetryAndUndoPreserveReviewedCardAfterWatermarkFailure() async throws {
        try await assertUndoRestoresFirstSnapshot(appendTurn: true, reviewFirstCard: true)
    }

    private func assertUndoRestoresFirstSnapshot(appendTurn: Bool, reviewFirstCard: Bool = false) async throws {
        let store = try makeStore()
        try await store.recordTurn(makeTurn(id: "retry-study", text: "学习 RAG 和智能体"))
        let first = MockLLM { _ in Self.stream([
            #"{"upserts":[{"text":"喜欢学新概念","category":"preference"}],"removeIDs":[],"reviewAdditions":[{"topic":"RAG","question":"先做什么？","answer":"检索资料","sourceTurnIDs":["retry-study"]}]}"#,
        ]) }
        let engine = makeEngine(store: store, mock: first)
        let injected = FailOnSecondCall()
        engine.onBeforeMutation = { try await injected.fire() }
        guard case .completed(let interrupted) = try await engine.runNow() else { return XCTFail() }
        XCTAssertNotNil(interrupted.partialFailure)
        XCTAssertEqual(interrupted.aboutEntriesWritten, 1)
        XCTAssertEqual(interrupted.reviewCardsAdded, 1)
        let beforeRetry = try await store.distillationWatermark()
        XCTAssertNil(beforeRetry)

        let reopened = try makeStore()
        var reviewed: ReviewCard?
        if reviewFirstCard {
            let cards = try await reopened.listReviewCards()
            let firstCard = try XCTUnwrap(cards.first)
            reviewed = try await reopened.recordReviewed(id: firstCard.id, at: firstCard.nextReviewAt)
            XCTAssertEqual(reviewed?.stage, 1)
            XCTAssertNotEqual(reviewed?.nextReviewAt, firstCard.nextReviewAt)
        }
        let retryID = appendTurn ? "new-study" : "retry-study"
        if appendTurn {
            try await reopened.recordTurn(makeTurn(id: retryID, text: "继续学习智能体", at: date.addingTimeInterval(1)))
        }
        let body = """
        {"upserts":[],"removeIDs":[],"reviewAdditions":[{"topic":"智能体","question":"能做什么？","answer":"调用工具","sourceTurnIDs":["\(retryID)"]}]}
        """
        let second = MockLLM { _ in Self.stream([body]) }
        guard case .completed(let retried) = try await makeEngine(store: reopened, mock: second).runNow() else {
            return XCTFail()
        }
        XCTAssertEqual(retried.reviewCardsAdded, 1)
        XCTAssertNil(retried.partialFailure)
        let cards = try await reopened.listReviewCards()
        XCTAssertEqual(cards.map(\.topic), ["RAG", "智能体"])
        if let reviewed { XCTAssertEqual(cards.first, reviewed) }
        let watermark = try await reopened.distillationWatermark()
        XCTAssertEqual(watermark?.messageID, retryID)
        let undone = try await reopened.undoLastConsolidation()
        XCTAssertTrue(undone)
        let restored = try await reopened.listReviewCards()
        let about = try await reopened.listAboutMe()
        XCTAssertEqual(restored, reviewed.map { [$0] } ?? [])
        XCTAssertTrue(about.isEmpty)
    }

    func testLightweightConsolidationDeduplicatesAdvancesWatermarkAndUndoPreservesLaterAdditions() async throws {
        let store = try makeStore()
        let outdated = try await store.upsertAboutMe(AboutMeEntry(text: "在赶周报", category: .status, updatedAt: date))
        _ = try await store.upsertAboutMe(AboutMeEntry(text: "喜欢绿茶", category: .preference, updatedAt: date))
        _ = try await store.upsertAboutMe(AboutMeEntry(text: "喜欢绿茶", category: .preference, updatedAt: date))
        let before = try await store.listAboutMe()
        try await store.recordTurn(makeTurn(id: "done", text: "周报已经写完了"))
        let response = """
        {"upserts":[{"text":"习惯早起","category":"personality"}],"removeIDs":["\(outdated.id)"]}
        """
        let mock = MockLLM { _ in Self.stream([response]) }
        let engine = makeEngine(store: store, mock: mock)
        guard case .completed(let report) = try await engine.runNow() else { return XCTFail() }
        XCTAssertEqual(report.aboutEntriesWritten, 3)
        XCTAssertEqual(report.proposalsFiled, 0)
        XCTAssertNil(report.partialFailure)
        XCTAssertEqual(report.watermarkMessageID, "done")
        let second = try await engine.runNow()
        XCTAssertEqual(second, .nothingToConsolidate)
        XCTAssertEqual(mock.requests.count, 1)
        let after = try await store.listAboutMe()
        XCTAssertEqual(after.map(\.text), ["喜欢绿茶", "习惯早起"])
        let later = try await store.upsertAboutMe(AboutMeEntry(text: "回答通俗些", category: .style, updatedAt: date))
        let reopened = try makeStore()
        let undone = try await reopened.undoLastConsolidation()
        XCTAssertTrue(undone)
        let restored = try await reopened.listAboutMe()
        XCTAssertEqual(restored, before + [later])
        let noSnapshot = try await reopened.undoLastConsolidation()
        XCTAssertFalse(noSnapshot)
    }

    func testConsolidationReportsPartialWriteAndClearRemovesSnapshot() async throws {
        let store = try makeStore()
        try await store.recordTurn(makeTurn(id: "learned", text: "平时喜欢绿茶"))
        let mock = MockLLM { _ in Self.stream([#"{"upserts":[{"text":"喜欢绿茶","category":"preference"}],"removeIDs":[]}"#]) }
        let engine = makeEngine(store: store, mock: mock)
        let injected = FailOnSecondCall()
        engine.onBeforeMutation = { try await injected.fire() }
        guard case .completed(let report) = try await engine.runNow() else { return XCTFail() }
        XCTAssertEqual(report.aboutEntriesWritten, 1)
        XCTAssertNotNil(report.partialFailure)
        let watermark = try await store.distillationWatermark()
        XCTAssertNil(watermark)
        _ = try await store.addTodo(title: "回家")
        _ = try await store.addReviewCard(topic: "二分", question: "什么条件？", answer: "单调", at: date)
        try await store.clearAllMemories()
        let about = try await store.listAboutMe()
        let todos = try await store.listTodos()
        let review = try await store.listReviewCards()
        let undo = try await engine.undoLastConsolidation()
        XCTAssertTrue(about.isEmpty && todos.isEmpty && review.isEmpty)
        XCTAssertFalse(undo)
    }

    func testConsolidationAndUndoBothRejectConcurrentEdits() async throws {
        let store = try makeStore()
        let before = try await store.upsertAboutMe(AboutMeEntry(text: "喜欢跑步", category: .preference, updatedAt: date))
        try await store.recordTurn(makeTurn(id: "running", text: "现在更喜欢骑车"))
        let plan = """
        {"upserts":[{"id":"\(before.id)","text":"更喜欢骑车","category":"preference"}],"removeIDs":[]}
        """
        let engine = makeEngine(store: store, mock: MockLLM { _ in Self.stream([plan]) })
        var edited = before
        edited.text = "也喜欢游泳"
        let userEdit = edited
        engine.onBeforeMutation = { _ = try await store.updateAboutMe(userEdit, expectedHash: before.versionHash) }
        await expectConflict { _ = try await engine.runNow() }
        let protected = try await store.listAboutMe()
        XCTAssertEqual(protected.first?.text, userEdit.text)

        engine.onBeforeMutation = nil
        _ = try await engine.runNow()
        let current = try await store.listAboutMe()
        var changed = try XCTUnwrap(current.first)
        changed.text = "改成徒步"
        _ = try await store.updateAboutMe(changed, expectedHash: current[0].versionHash)
        await expectConflict { _ = try await engine.undoLastConsolidation() }
        let kept = try await store.listAboutMe()
        XCTAssertEqual(kept.first?.text, changed.text)
    }

    func testRecentContextLoadsNewestTurnsAcrossDaysAndAfterReopen() async throws {
        let store = try makeStore()
        let session = try await store.rotateSessionIfIdle(at: date, idleTimeout: 1800)
        let dates = (0..<3).map { date.addingTimeInterval(Double($0) * 86_400) }
        for (index, time) in dates.enumerated() {
            try await store.recordTurn(makeTurn(id: "turn\(index)", text: "中文\(index)", session: session, at: time))
        }
        try await store.recordTurn(makeTurn(id: "other", text: "另一个会话", session: "other", at: dates[2]))
        let reopened = try makeStore()
        let turns = try await reopened.recentContext(sessionID: session, maxTurns: 2, maxTokens: 100)
        XCTAssertEqual(turns.map(\.user.id), ["turn1", "turn2"])
        let tooSmall = try await reopened.recentContext(sessionID: session, maxTurns: 2, maxTokens: 1)
        XCTAssertTrue(tooSmall.isEmpty)
    }

    func testRedirectDelegateRejectsCrossOriginAndDowngrade() async throws {
        let original = try XCTUnwrap(URL(string: "https://api.example.invalid/v1/chat/completions"))
        var post = URLRequest(url: original)
        post.httpMethod = "POST"
        post.httpBody = Data("测试内容".utf8)
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: post)
        defer { task.cancel(); session.invalidateAndCancel() }
        let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 307, httpVersion: nil, headerFields: nil))
        let guardDelegate = LLMRedirectGuard()
        for (raw, allowed) in [
            ("https://API.example.invalid:443/next", true),
            ("https://api.example.invalid:444/next", false),
            ("http://api.example.invalid/next", false),
            ("https://evil.example.invalid/next", false),
            ("https://user@api.example.invalid/next", false),
        ] {
            var redirected = post
            redirected.url = URL(string: raw)
            let decision = await guardDelegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: redirected)
            XCTAssertEqual(decision != nil, allowed, raw)
        }
    }

    func testSSERejectsOversizedLineAndTotalAndAcceptsCRLF() throws {
        var line = SSEAssembler()
        _ = line.consume(Data(repeating: 0x78, count: LLMTransport.maxLineBytes))
        XCTAssertFalse(line.failed)
        _ = line.consume(Data([0x78]))
        XCTAssertTrue(line.failed)
        XCTAssertThrowsError(try line.finish())

        var total = SSEAssembler()
        let block = Data(String(repeating: ": heartbeat\n", count: 1600).utf8)
        for _ in 0...(LLMTransport.maxResponseBytes / block.count) {
            _ = total.consume(block)
        }
        XCTAssertTrue(total.failed)
        XCTAssertThrowsError(try total.finish())

        var regular = SSEAssembler()
        _ = regular.consume(Data("data: [DONE]\r\n".utf8))
        XCTAssertNoThrow(try regular.finish())
    }

    private var memoryURL: URL { root.appendingPathComponent("memory") }

    private func makeStore() throws -> MarkdownMemoryStore {
        let now = date
        return try MarkdownMemoryStore(memoryDirectory: memoryURL, runtimeDirectory: root.appendingPathComponent("run"), now: { now })
    }

    private func makeTurn(id: String, text: String, session: String = "test", at time: Date? = nil) -> ConversationTurn {
        let time = time ?? date
        return ConversationTurn(sessionID: session, user: ConversationMessage(id: id, text: text, timestamp: time),
                                assistant: ConversationMessage(id: "reply-" + id, text: "好呀", timestamp: time.addingTimeInterval(0.001)))
    }

    private func makeEngine(store: MarkdownMemoryStore, mock: MockLLM) -> SleepConsolidator {
        SleepConsolidator(store: store, client: mock,
                          policy: SleepConsolidationPolicy(isEnabled: true, writeDailyJournal: false,
                                                           highConfidenceThreshold: 0.8, idleThreshold: 600))
    }

    private static func visible(_ output: AsyncThrowingStream<LLMOutputChunk, Error>) async throws -> String {
        var text = ""
        for try await chunk in output {
            if case .text(let value) = chunk { text += value }
        }
        return text
    }

    private static func stream(_ pieces: [String]) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        AsyncThrowingStream { writer in
            for piece in pieces { writer.yield(.text(piece)) }
            writer.finish()
        }
    }

    private func expectConflict(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("过期版本应该被拒绝")
        } catch {
            XCTAssertEqual(error as? MemoryStoreError, .versionConflict)
        }
    }

    private func expectCleared(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("清空前的写入应该被拒绝")
        } catch {
            XCTAssertEqual(error as? MemoryStoreError, .consolidationCleared)
        }
    }
}

private final class MockLLM: LLMClientProtocol, @unchecked Sendable {
    let reply: @Sendable (LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error>
    private let lock = NSLock()
    private var captured: [LLMRequest] = []
    var requests: [LLMRequest] { lock.withLock { captured } }

    init(_ reply: @escaping @Sendable (LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error>) {
        self.reply = reply
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        lock.withLock { captured.append(request) }
        return reply(request)
    }

    func testConnection() async throws {}
}

private final class CaptureLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [MemoryCaptureNotice] = []
    var notices: [MemoryCaptureNotice] { lock.withLock { items } }
    func append(_ item: MemoryCaptureNotice) { lock.withLock { items.append(item) } }
}

private actor FailOnSecondCall {
    private var calls = 0

    func fire() throws {
        calls += 1
        if calls == 2 { throw CocoaError(.fileWriteUnknown) }
    }
}
