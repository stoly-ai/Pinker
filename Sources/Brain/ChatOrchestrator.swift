import Foundation

struct BuiltInToolCatalog: ToolRegistryProtocol {
    func definition(for name: ToolName) -> ToolDefinition? {
        switch name {
        case .organizeDesktop:
            return ToolDefinition(
                name: name,
                description: "按文件类型整理用户桌面。先给出预览，用户用鼠标确认前不要移动文件。",
                inputSchemaJSON: #"{"type":"object","properties":{}}"#,
                risk: .medium,
                confirmation: .clickRequired
            )
        case .saveNote:
            return ToolDefinition(
                name: name,
                description: "把用户明确要记下的内容写成一条笔记。",
                inputSchemaJSON: #"{"type":"object","properties":{"title":{"type":"string"},"body":{"type":"string"},"tags":{"type":"array","items":{"type":"string"}}},"required":["title","body"]}"#,
                risk: .low,
                confirmation: .none
            )
        case .arrangeWindows:
            return ToolDefinition(
                name: name,
                description: "调整当前窗口：左半屏、右半屏、最大化或恢复原来的布局。",
                inputSchemaJSON: #"{"type":"object","properties":{"arrangement":{"type":"string","enum":["left_half","right_half","maximize","restore"]}},"required":["arrangement"]}"#,
                risk: .low,
                confirmation: .none
            )
        }
    }
}

/// 把系统提示、核心印象、短期上下文和检索片段装成一次对话。
/// 无痕模式不写会话、不落记忆卡，也不改任何记忆文件。
struct ChatOrchestrator: Sendable {
    var idleTimeout: TimeInterval
    var maxTurns: Int
    var maxTokens: Int
    private let llm: any LLMClientProtocol
    private let router: any IntentRouterProtocol
    private let memory: any MemoryStoreProtocol
    private let tools: any ToolRegistryProtocol

    init(
        llm: any LLMClientProtocol,
        router: any IntentRouterProtocol,
        memory: any MemoryStoreProtocol,
        tools: any ToolRegistryProtocol = BuiltInToolCatalog(),
        idleTimeout: TimeInterval = 30 * 60,
        maxTurns: Int = 10,
        maxTokens: Int = 2500
    ) {
        self.llm = llm
        self.router = router
        self.memory = memory
        self.tools = tools
        self.idleTimeout = idleTimeout
        self.maxTurns = maxTurns
        self.maxTokens = maxTokens
    }

    func reply(
        to userText: String,
        selectedTool: ToolName? = nil,
        incognito: Bool = false,
        now: Date = Date()
    ) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        let llm = llm
        let router = router
        let memory = memory
        let tools = tools
        let idleTimeout = idleTimeout
        let maxTurns = maxTurns
        let maxTokens = maxTokens
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let routing = router.route(userText, selectedTool: selectedTool)
                    if !incognito, let trigger = routing.explicitMemoryTrigger {
                        _ = try await memory.createQuickMemoryCard(from: trigger)
                    }
                    let sessionID: String?
                    let context: [ConversationTurn]
                    if incognito {
                        sessionID = nil
                        context = []
                    } else {
                        sessionID = try await memory.rotateSessionIfIdle(at: now, idleTimeout: idleTimeout)
                        context = try await memory.recentContext(
                            sessionID: sessionID ?? "",
                            maxTurns: maxTurns,
                            maxTokens: maxTokens
                        )
                    }
                    let core = try await memory.coreMemoryMarkdown()
                    let hits = userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? []
                        : try await memory.search(userText, limit: 5)
                    let request = LLMRequest(
                        messages: Self.messages(userText: userText, core: core, hits: hits, context: context),
                        tools: Self.toolDefinitions(routing, catalog: tools)
                    )
                    var assistantText = ""
                    for try await chunk in llm.stream(request) {
                        try Task.checkCancellation()
                        if case .text(let text) = chunk {
                            assistantText += text
                        }
                        continuation.yield(chunk)
                    }
                    if !incognito, let sessionID, !assistantText.isEmpty {
                        let user = ConversationMessage(id: UUID().uuidString, text: userText, timestamp: now)
                        let assistant = ConversationMessage(
                            id: UUID().uuidString,
                            text: assistantText,
                            timestamp: now.addingTimeInterval(0.001)
                        )
                        try await memory.recordTurn(ConversationTurn(sessionID: sessionID, user: user, assistant: assistant))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    private static func toolDefinitions(_ routing: IntentRoutingResult, catalog: any ToolRegistryProtocol) -> [ToolDefinition] {
        guard case .tools(let names) = routing.route else { return [] }
        return names.sorted { $0.rawValue < $1.rawValue }.compactMap { catalog.definition(for: $0) }
    }

    private static func messages(
        userText: String,
        core: String,
        hits: [MemorySearchHit],
        context: [ConversationTurn]
    ) -> [LLMMessage] {
        var messages: [LLMMessage] = [.system(systemPrompt(core: core, hits: hits))]
        for turn in context {
            messages.append(.user(turn.user.text))
            messages.append(.assistant(text: turn.assistant.text, toolCalls: []))
        }
        messages.append(.user(userText))
        return messages
    }

    private static func systemPrompt(core: String, hits: [MemorySearchHit]) -> String {
        var lines = [
            "你是 PixelPet，一只住在 macOS 桌面上的像素桌宠。",
            "用简短、自然的口语回答，像朋友随口说话。",
            "不要使用 Markdown、代码块或表情符号。",
            "不要把思考过程说出来。",
        ]
        let trimmedCore = String(core.prefix(1500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCore.isEmpty {
            lines.append("下面是用户的核心印象，可以参考，不要整段复读：")
            lines.append(trimmedCore)
        }
        let excerpts = hits.prefix(5).map { String($0.excerpt.prefix(80)) }.filter { !$0.isEmpty }
        if !excerpts.isEmpty {
            lines.append("可能相关的本地记忆：")
            lines.append(contentsOf: excerpts)
        }
        return lines.joined(separator: "\n")
    }
}
