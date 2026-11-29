import Foundation
import XCTest
@testable import PixelPet

final class LLMClientAndRouterTests: XCTestCase {
    func testPresetsCoverCloudAndLocalOllama() {
        let names = LLMProviderPreset.allCases.map(\.displayName)
        XCTAssertTrue(names.contains("OpenAI"))
        XCTAssertTrue(names.contains("DeepSeek"))
        XCTAssertTrue(names.contains("通义千问"))
        XCTAssertTrue(names.contains("硅基流动"))
        XCTAssertTrue(names.contains("本地 Ollama"))
        XCTAssertEqual(LLMProviderPreset.ollama.baseURL.absoluteString, "http://127.0.0.1:11434/v1")
        XCTAssertFalse(LLMProviderPreset.ollama.requiresAPIKey)
        XCTAssertTrue(LLMProviderPreset.openAI.requiresAPIKey)
    }

    func testSSESplitReasoningAndThinkTagsStayOutOfText() async throws {
        let line = try sseLine(["content": "你"])
        let split = line.count / 2
        let reasoning = try sseLine(["reasoning_content": "先想", "reasoning": "再想"])
        let think1 = try sseLine(["content": "<thi"])
        let think2 = try sseLine(["content": "nk>内部</thi"])
        let think3 = try sseLine(["content": "nk>外面"])
        let done = Data("data: [DONE]\n".utf8)
        let client = client(chunks: [
            Data(line.prefix(split)),
            Data(line.dropFirst(split)),
            reasoning,
            think1,
            think2,
            think3,
            done,
        ])
        let chunks = try await collect(client.stream(LLMRequest(messages: [.user("hi")], tools: [])))
        let text = chunks.compactMap { chunk -> String? in
            if case .text(let value) = chunk { return value }
            return nil
        }.joined()
        let reasoningText = chunks.compactMap { chunk -> String? in
            if case .reasoning(let value) = chunk { return value }
            return nil
        }.joined()
        XCTAssertEqual(text, "你外面")
        XCTAssertEqual(reasoningText, "先想再想内部")
        XCTAssertFalse(text.contains("先想"))
        XCTAssertFalse(text.contains("内部"))
        XCTAssertFalse(chunks.contains(.text("[DONE]")))
    }

    func testToolCallDeltasAssembleOneExecutableCall() async throws {
        let first = try sseLine([
            "tool_calls": [[
                "index": 0,
                "id": "call_1",
                "function": ["name": "save_", "arguments": "{\"ti"],
            ]],
        ])
        let second = try sseLine([
            "tool_calls": [[
                "index": 0,
                "function": ["name": "note", "arguments": "tle\":\"门禁\"}"],
            ]],
        ])
        let client = client(chunks: [first, second, Data("data: [DONE]\n".utf8)])
        let chunks = try await collect(client.stream(LLMRequest(messages: [.user("记一下")], tools: [])))
        let deltas = chunks.compactMap { chunk -> LLMToolCallDelta? in
            if case .toolCallDelta(let delta) = chunk { return delta }
            return nil
        }
        XCTAssertEqual(deltas.count, 2)
        let calls = chunks.compactMap { chunk -> LLMToolCall? in
            if case .toolCall(let call) = chunk { return call }
            return nil
        }
        XCTAssertEqual(calls, [LLMToolCall(id: "call_1", name: "save_note", argumentsJSON: "{\"title\":\"门禁\"}")])
    }

    func testCancellationPropagates() async throws {
        let first = try sseLine(["content": "啊"])
        let gotText = Flag()
        let bodyCancelled = Flag()
        let transport = LLMTransport { _ in
            LLMTransportResponse(statusCode: 200, body: AsyncThrowingStream { continuation in
                let producer = Task.detached {
                    continuation.yield(first)
                    do {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        continuation.finish()
                    } catch is CancellationError {
                        bodyCancelled.value = true
                        continuation.finish(throwing: CancellationError())
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { reason in
                    if case .cancelled = reason { producer.cancel() }
                }
            })
        }
        let client = LLMClient(configuration: LLMClientConfiguration(preset: .openAI, apiKey: "sk-test"), transport: transport)
        let cancelled = await Task.detached { () -> Bool in
            let stream = client.stream(LLMRequest(messages: [.user("hi")], tools: []))
            let consumer = Task.detached {
                do {
                    for try await chunk in stream {
                        if case .text = chunk { gotText.value = true }
                    }
                } catch {}
            }
            for _ in 0..<50 {
                if gotText.value { break }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            consumer.cancel()
            _ = await consumer.value
            for _ in 0..<20 where !bodyCancelled.value {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return bodyCancelled.value
        }.value
        XCTAssertTrue(gotText.value)
        XCTAssertTrue(cancelled)
    }

    func testMissingKeyDoesNotCallTransport() async {
        let called = Flag()
        let transport = LLMTransport { _ in
            called.value = true
            return LLMTransportResponse(statusCode: 200, body: Self.emptyBody())
        }
        let client = LLMClient(configuration: LLMClientConfiguration(preset: .openAI, apiKey: "  "), transport: transport)
        do {
            try await client.testConnection()
            XCTFail("缺少 Key 应该失败")
        } catch let error as LLMClientError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("意外错误")
        }
        XCTAssertFalse(called.value)
    }

    func testConnectionErrorsStayStructuredAndNeverIncludeTheKey() async {
        let secret = "sk-test-DoNotLeak"
        let cases: [(Int?, URLError.Code?, LLMClientError)] = [
            (401, nil, .authenticationFailed),
            (404, nil, .modelNotFound("[redacted]")),
            (nil, .cannotConnectToHost, .unreachable(.network)),
            (nil, .timedOut, .unreachable(.timedOut)),
            (nil, .appTransportSecurityRequiresSecureConnection, .unreachable(.appTransportSecurity)),
        ]
        for item in cases {
            let transport = LLMTransport { request in
                if item.1 != nil {
                    throw URLError(item.1!)
                }
                return LLMTransportResponse(statusCode: item.0 ?? 500, body: Self.emptyBody("invalid \(secret)"))
            }
            let client = LLMClient(
                configuration: LLMClientConfiguration(preset: .openAI, model: secret, apiKey: secret),
                transport: transport
            )
            do {
                try await client.testConnection()
                XCTFail("应该失败")
            } catch let error as LLMClientError {
                XCTAssertEqual(error, item.2)
                XCTAssertFalse(String(reflecting: error).contains(secret))
                XCTAssertFalse((error.errorDescription ?? "").contains(secret))
            } catch {
                XCTFail("应该收成结构化错误")
            }
        }

        let leaky = LLMTransport { _ in
            throw LeakyError(secret: secret)
        }
        let client = LLMClient(configuration: LLMClientConfiguration(preset: .openAI, apiKey: secret), transport: leaky)
        do {
            try await client.testConnection()
            XCTFail("应该失败")
        } catch let error as LLMClientError {
            XCTAssertEqual(error, .unreachable(.network))
            XCTAssertFalse(String(reflecting: error).contains(secret))
        } catch {
            XCTFail("不能把带 Key 的底层错误原样抛出")
        }
    }

    func testDescriptionAndBodyErrorsNeverExposeTheMarker() async {
        let marker = "MARK-9f3c-secret"
        let url = URL(string: "https://alice:\(marker)@example.test/v1?token=\(marker)")!
        let configuration = LLMClientConfiguration(baseURL: url, model: marker, apiKey: marker, requiresAPIKey: true)
        let described = String(describing: configuration)
        XCTAssertFalse(described.contains(marker))
        XCTAssertFalse(described.contains("alice"))
        XCTAssertFalse(described.contains("token="))
        XCTAssertTrue(described.contains("example.test"))

        let transport = LLMTransport { _ in
            LLMTransportResponse(statusCode: 200, body: AsyncThrowingStream { continuation in
                continuation.finish(throwing: LeakyError(secret: marker))
            })
        }
        let client = LLMClient(configuration: configuration, transport: transport)
        do {
            try await client.testConnection()
            XCTFail("读响应体失败时应该报错")
        } catch {
            XCTAssertFalse(String(reflecting: error).contains(marker))
            XCTAssertFalse(String(describing: error).contains(marker))
        }
    }

    func testShortKeyAndPathMarkerStayOutOfDescriptionAndErrors() async {
        let marker = "k3x"
        let url = URL(string: "https://example.test/v1/\(marker)/secret")!
        let configuration = LLMClientConfiguration(baseURL: url, model: marker, apiKey: marker, requiresAPIKey: true)
        let described = String(describing: configuration)
        XCTAssertFalse(described.contains(marker))
        XCTAssertTrue(described.contains("example.test"))
        XCTAssertFalse(described.contains("/v1/"))

        let transport = LLMTransport { _ in
            LLMTransportResponse(statusCode: 404, body: Self.emptyBody("{}"))
        }
        let client = LLMClient(configuration: configuration, transport: transport)
        do {
            try await client.testConnection()
            XCTFail("短密钥也应该走统一报错")
        } catch {
            XCTAssertFalse(String(reflecting: error).contains(marker))
            XCTAssertFalse(String(describing: error).contains(marker))
        }
    }

    func testConnectionRejectsAMissingModelInASuccessfulList() async {
        let transport = LLMTransport { _ in
            LLMTransportResponse(statusCode: 200, body: Self.emptyBody(#"{"data":[{"id":"other-model"}]}"#))
        }
        let client = LLMClient(
            configuration: LLMClientConfiguration(preset: .openAI, model: "gpt-4o-mini", apiKey: "sk-test"),
            transport: transport
        )
        do {
            try await client.testConnection()
            XCTFail("列表里没有所选模型时应该失败")
        } catch let error as LLMClientError {
            XCTAssertEqual(error, .modelNotFound("gpt-4o-mini"))
        } catch {
            XCTFail("应该是模型不存在")
        }
    }

    func testTruncatedToolCallIsNotExecutableAndDoneStopsTheStream() async throws {
        let partial = try sseLine([
            "tool_calls": [[
                "index": 0,
                "id": "call_1",
                "function": ["name": "save_note", "arguments": "{\"title\":"],
            ]],
        ])
        let broken = client(chunks: [partial])
        var seen: [LLMOutputChunk] = []
        do {
            for try await chunk in broken.stream(LLMRequest(messages: [.user("记")], tools: [])) {
                seen.append(chunk)
            }
            XCTFail("半截参数断流应该失败")
        } catch let error as LLMClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
        XCTAssertFalse(seen.contains { if case .toolCall = $0 { return true } else { return false } })

        let hung = Flag()
        let transport = LLMTransport { _ in
            LLMTransportResponse(statusCode: 200, body: AsyncThrowingStream { continuation in
                let producer = Task.detached {
                    continuation.yield(Data("data: [DONE]\n".utf8))
                    do {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        hung.value = true
                        continuation.finish()
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { reason in
                    if case .cancelled = reason { producer.cancel() }
                }
            })
        }
        let doneClient = LLMClient(configuration: LLMClientConfiguration(preset: .openAI, apiKey: "sk-test"), transport: transport)
        let started = Date()
        _ = try await collect(doneClient.stream(LLMRequest(messages: [.user("hi")], tools: [])))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.8)
        XCTAssertFalse(hung.value)
    }

    func testPlainTextStreamWithoutACleanEndThrows() async throws {
        let half = try sseLine(["content": "半句还没说完"])
        let broken = client(chunks: [half])
        do {
            for try await _ in broken.stream(LLMRequest(messages: [.user("hi")], tools: [])) {}
            XCTFail("纯文本没有正常结束就断流应该失败")
        } catch let error as LLMClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testLengthAndContentFilterNeverDeliverToolCalls() async throws {
        for reason in ["length", "content_filter"] {
            let call = try sseChoice(
                delta: [
                    "tool_calls": [[
                        "index": 0,
                        "id": "call_\(reason)",
                        "function": ["name": "save_note", "arguments": "{\"title\":\"门禁\"}"],
                    ]],
                ],
                finish: reason
            )
            var payload = call
            payload.append(Data("data: [DONE]\n".utf8))
            var seen: [LLMOutputChunk] = []
            do {
                for try await chunk in client(chunks: [payload]).stream(LLMRequest(messages: [.user("记")], tools: [])) {
                    seen.append(chunk)
                }
                XCTFail("\(reason) 结束后不能当成完整工具调用")
            } catch let error as LLMClientError {
                XCTAssertEqual(error, .invalidResponse)
            }
            XCTAssertFalse(seen.contains { if case .toolCall = $0 { return true } else { return false } })
        }
    }

    func testOllamaDetectionUsesAShortProbe() async throws {
        let seen = ProbeCapture()
        let up = LLMTransport { request in
            seen.url = request.url?.absoluteString
            seen.timeout = request.timeoutInterval
            return LLMTransportResponse(statusCode: 200, body: Self.emptyBody(#"{"models":[]}"#))
        }
        let client = LLMClient(configuration: LLMClientConfiguration(preset: .ollama), transport: up)
        let url = try await client.detectLocalOllama()
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:11434/v1")
        XCTAssertEqual(seen.url, "http://127.0.0.1:11434/api/tags")
        XCTAssertLessThanOrEqual(seen.timeout, 2)

        let down = LLMClient(
            configuration: LLMClientConfiguration(preset: .ollama),
            transport: LLMTransport { _ in throw URLError(.cannotConnectToHost) }
        )
        let missing = try await down.detectLocalOllama()
        XCTAssertNil(missing)
    }

    func testRouterKeepsChatFreeOfToolsAndCapturesExplicitMemory() {
        let router = IntentRouter()
        let chat = router.route("今天天气不错", selectedTool: nil)
        XCTAssertEqual(chat, IntentRoutingResult(route: .conversation, explicitMemoryTrigger: nil))

        let desktop = router.route("帮我整理桌面", selectedTool: nil)
        XCTAssertEqual(desktop.route, .tools([.organizeDesktop]))
        XCTAssertNil(desktop.explicitMemoryTrigger)

        let windows = router.route("左边来个左半屏", selectedTool: nil)
        XCTAssertEqual(windows.route, .tools([.arrangeWindows]))

        let undoWindow = router.route("撤销窗口", selectedTool: nil)
        XCTAssertEqual(undoWindow.route, .tools([.arrangeWindows]))

        let bareUndo = router.route("撤销", selectedTool: nil)
        XCTAssertEqual(bareUndo.route, .tools([.organizeDesktop]))

        let memory = router.route("记住我只喝美式", selectedTool: nil)
        XCTAssertEqual(memory, IntentRoutingResult(route: .conversation, explicitMemoryTrigger: "我只喝美式"))
        XCTAssertEqual(router.route("帮我记一下门禁 4821", selectedTool: nil).explicitMemoryTrigger, "门禁 4821")
        XCTAssertEqual(router.route("我决定周末不加班", selectedTool: nil).explicitMemoryTrigger, "周末不加班")
        XCTAssertEqual(router.route("我打算明天交报告", selectedTool: nil).explicitMemoryTrigger, "明天交报告")
        XCTAssertEqual(router.route("以后都用深色主题", selectedTool: nil).explicitMemoryTrigger, "用深色主题")
        XCTAssertNil(router.route("我记得昨天很晚", selectedTool: nil).explicitMemoryTrigger)

        let picked = router.route("你好", selectedTool: .saveNote)
        XCTAssertEqual(picked, IntentRoutingResult(route: .tools([.saveNote]), explicitMemoryTrigger: nil))

        let both = router.route("帮我记一下门禁 4821", selectedTool: nil)
        XCTAssertEqual(both.route, .tools([.saveNote]))
    }

    func testOrchestratorAssemblesContextAndSkipsWritesWhenIncognito() async throws {
        let memory = MemorySpy()
        memory.core = "只喝美式"
        memory.hits = [
            MemorySearchHit(
                documentID: "note",
                kind: .note,
                relativePath: "notes/a.md",
                messageID: nil,
                title: "咖啡",
                excerpt: "美式不加糖",
                matchedColumns: [.naturalLanguage],
                score: 1,
                invalidAt: nil
            ),
        ]
        memory.context = [
            ConversationTurn(
                sessionID: "session-1",
                user: ConversationMessage(id: "u", text: "上次说了门禁", timestamp: Date(timeIntervalSince1970: 10)),
                assistant: ConversationMessage(id: "a", text: "记下了", timestamp: Date(timeIntervalSince1970: 11))
            ),
        ]
        let llm = ScriptedLLM(chunks: [.reasoning("不要说出来"), .text("好的")])
        let orchestrator = ChatOrchestrator(llm: llm, router: IntentRouter(), memory: memory)
        let chunks = try await collect(orchestrator.reply(to: "记住我只喝美式", now: Date(timeIntervalSince1970: 1_700_000_000)))
        XCTAssertEqual(chunks, [.reasoning("不要说出来"), .text("好的")])
        let request = try XCTUnwrap(llm.requests.first)
        XCTAssertTrue(request.tools.isEmpty)
        guard case .system(let system) = request.messages[0] else {
            return XCTFail("第一条应该是系统提示")
        }
        XCTAssertTrue(system.contains("简短"))
        XCTAssertTrue(system.contains("只喝美式"))
        XCTAssertTrue(system.contains("美式不加糖"))
        XCTAssertTrue(request.messages.contains(.user("上次说了门禁")))
        XCTAssertEqual(memory.cards, ["我只喝美式"])
        XCTAssertEqual(memory.turns.map(\.assistant.text), ["好的"])

        memory.cards.removeAll()
        memory.turns.removeAll()
        llm.clear()
        _ = try await collect(orchestrator.reply(to: "帮我整理桌面"))
        XCTAssertEqual(llm.requests.last?.tools.map(\.name), [.organizeDesktop])

        llm.clear()
        _ = try await collect(orchestrator.reply(to: "你好", selectedTool: .saveNote))
        XCTAssertEqual(llm.requests.last?.tools.map(\.name), [.saveNote])

        memory.cards.removeAll()
        memory.turns.removeAll()
        let before = memory.calls
        _ = try await collect(orchestrator.reply(to: "记住我只喝美式", incognito: true))
        XCTAssertTrue(memory.cards.isEmpty)
        XCTAssertTrue(memory.turns.isEmpty)
        let writes = Set(memory.calls.dropFirst(before.count))
        XCTAssertFalse(writes.contains("createQuickMemoryCard"))
        XCTAssertFalse(writes.contains("recordTurn"))
        XCTAssertFalse(writes.contains("rotateSessionIfIdle"))
        XCTAssertFalse(writes.contains("updateCoreMemoryByUser"))
        XCTAssertFalse(writes.contains("updateCoreMemorySummaryByAI"))
        XCTAssertFalse(writes.contains("updateDocumentMarkdown"))
    }

    private func client(chunks: [Data]) -> LLMClient {
        LLMClient(
            configuration: LLMClientConfiguration(preset: .openAI, apiKey: "sk-test"),
            transport: LLMTransport { _ in
                LLMTransportResponse(statusCode: 200, body: Self.chunkBody(chunks))
            }
        )
    }

    private func sseLine(_ delta: [String: Any]) throws -> Data {
        try sseChoice(delta: delta, finish: nil)
    }

    private func sseChoice(delta: [String: Any], finish: String?) throws -> Data {
        var choice: [String: Any] = ["delta": delta]
        if let finish { choice["finish_reason"] = finish }
        let object: [String: Any] = ["choices": [choice]]
        var line = Data("data: ".utf8)
        line.append(try JSONSerialization.data(withJSONObject: object))
        line.append(0x0A)
        return line
    }

    private static func chunkBody(_ chunks: [Data]) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }

    private static func emptyBody(_ text: String = "") -> AsyncThrowingStream<Data, Error> {
        chunkBody([Data(text.utf8)])
    }

    private func collect(_ stream: AsyncThrowingStream<LLMOutputChunk, Error>) async throws -> [LLMOutputChunk] {
        var items: [LLMOutputChunk] = []
        for try await item in stream { items.append(item) }
        return items
    }
}

private struct LeakyError: Error, CustomStringConvertible {
    var secret: String
    var description: String { "服务器拒绝了 \(secret)" }
}

private final class Flag: @unchecked Sendable {
    var value = false
}

private final class ProbeCapture: @unchecked Sendable {
    var url: String?
    var timeout: TimeInterval = 0
}

private final class ScriptedLLM: LLMClientProtocol, @unchecked Sendable {
    var chunks: [LLMOutputChunk]
    private let lock = NSLock()
    private var stored: [LLMRequest] = []

    init(chunks: [LLMOutputChunk]) {
        self.chunks = chunks
    }

    var requests: [LLMRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func clear() {
        lock.lock()
        stored.removeAll()
        lock.unlock()
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        lock.lock()
        stored.append(request)
        let chunks = chunks
        lock.unlock()
        return AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }

    func testConnection() async throws {}

    func detectLocalOllama() async throws -> URL? { nil }
}

private final class MemorySpy: MemoryStoreProtocol, @unchecked Sendable {
    let lock = NSLock()
    var calls: [String] = []
    var core = ""
    var hits: [MemorySearchHit] = []
    var cards: [String] = []
    var turns: [ConversationTurn] = []
    var context: [ConversationTurn] = []

    func rotateSessionIfIdle(at date: Date, idleTimeout: TimeInterval) async throws -> String {
        mark("rotateSessionIfIdle")
        return "session-1"
    }

    func recentContext(sessionID: String, maxTurns: Int, maxTokens: Int) async throws -> [ConversationTurn] {
        mark("recentContext")
        return context
    }

    func recordTurn(_ turn: ConversationTurn) async throws {
        mark("recordTurn")
        appendTurn(turn)
    }

    func saveNote(_ note: MemoryNote) async throws -> String {
        mark("saveNote")
        return "notes/x.md"
    }

    func createQuickMemoryCard(from extractedText: String) async throws -> String {
        mark("createQuickMemoryCard")
        appendCard(extractedText)
        return "memories/thoughts/x.md"
    }

    func search(_ query: String, limit: Int) async throws -> [MemorySearchHit] {
        mark("search")
        return hits
    }

    func coreMemoryMarkdown() async throws -> String {
        mark("coreMemoryMarkdown")
        return core
    }

    func updateCoreMemoryByUser(_ markdown: String) async throws { mark("updateCoreMemoryByUser") }
    func updateCoreMemorySummaryByAI(_ summaryMarkdown: String) async throws { mark("updateCoreMemorySummaryByAI") }
    func documentMarkdown(id: String) async throws -> String { "doc" }
    func updateDocumentMarkdown(id: String, markdown: String) async throws { mark("updateDocumentMarkdown") }
    func syncExternalChange(at url: URL) async throws { mark("syncExternalChange") }
    func rebuildIndex() async throws { mark("rebuildIndex") }
    func clearAllMemories() async throws { mark("clearAllMemories") }
    func distillationWatermark() async throws -> MemoryDistillationWatermark? { nil }
    func setDistillationWatermark(_ watermark: MemoryDistillationWatermark) async throws { mark("setDistillationWatermark") }
    func submitProposal(action: MemoryProposalAction, reason: String) async throws -> MemoryChangeProposal {
        MemoryChangeProposal(id: "p", action: action, reason: reason, createdAt: Date(), status: .pending)
    }
    func proposals(status: MemoryProposalStatus?, limit: Int) async throws -> [MemoryChangeProposal] { [] }
    func resolveProposal(id: String, decision: MemoryProposalDecision) async throws -> MemoryChangeProposal {
        MemoryChangeProposal(id: id, action: .delete(targetDocumentID: "x"), reason: "", createdAt: Date(), status: .rejected)
    }
    func recentAIChanges(limit: Int) async throws -> [MemoryRollbackSnapshot] { [] }
    func rollbackAIChange(id: String) async throws { mark("rollbackAIChange") }

    private func mark(_ name: String) {
        lock.lock()
        calls.append(name)
        lock.unlock()
    }

    private func appendTurn(_ turn: ConversationTurn) {
        lock.lock()
        turns.append(turn)
        lock.unlock()
    }

    private func appendCard(_ text: String) {
        lock.lock()
        cards.append(text)
        lock.unlock()
    }
}
