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
        now: Date = Date(),
        onMemoryCapture: (@Sendable (MemoryCaptureNotice) -> Void)? = nil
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
                    let structuredStore = incognito ? nil : memory as? MarkdownMemoryStore
                    let generation = try await structuredStore?.clearGeneration()
                    let routing = router.route(userText, selectedTool: selectedTool)
                    if !incognito, let trigger = routing.explicitMemoryTrigger {
                        if let structuredStore, let generation {
                            _ = try await structuredStore.createQuickMemoryCard(from: trigger, expectedClearGeneration: generation)
                        } else {
                            _ = try await memory.createQuickMemoryCard(from: trigger)
                        }
                    }
                    let sessionID: String?
                    let context: [ConversationTurn]
                    if incognito {
                        sessionID = nil
                        context = []
                    } else {
                        if let structuredStore {
                            sessionID = try await structuredStore.rotateSessionIfIdle(
                                at: now, idleTimeout: idleTimeout, expectedClearGeneration: generation
                            )
                        } else {
                            sessionID = try await memory.rotateSessionIfIdle(at: now, idleTimeout: idleTimeout)
                        }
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
                    var captureContext: String?
                    var about: [AboutMeEntry] = []
                    if let structuredStore {
                        let todos = (try? await structuredStore.listTodos()) ?? []
                        let cards = (try? await structuredStore.listReviewCards()) ?? []
                        about = (try? await structuredStore.listAboutMe()) ?? []
                        let formatter = ISO8601DateFormatter()
                        formatter.timeZone = .current
                        let dateText = formatter.string(from: now)
                        let openTodos = todos.lazy.filter { !$0.isCompleted }.prefix(20).map { String($0.title.prefix(100)) }
                        let reviewTopics = cards.lazy.filter { !$0.mastered }.prefix(20).map { String($0.topic.prefix(100)) }
                        captureContext = "当前本地时间：\(dateText)；未完成待办：\(openTodos)；复习主题：\(reviewTopics)。"
                    }
                    let request = LLMRequest(
                        messages: Self.messages(userText: userText, core: core, hits: hits, context: context,
                                                about: about, captureContext: captureContext),
                        tools: Self.toolDefinitions(routing, catalog: tools)
                    )
                    var assistantText = ""
                    var filter = MemoryCaptureFilter()
                    for try await chunk in llm.stream(request) {
                        try Task.checkCancellation()
                        if case .text(let text) = chunk {
                            let visible = filter.consume(text)
                            if !visible.isEmpty {
                                assistantText += visible
                                continuation.yield(.text(visible))
                            }
                        } else {
                            continuation.yield(chunk)
                        }
                    }
                    try Task.checkCancellation()
                    let finalText = filter.finish()
                    if !finalText.isEmpty {
                        assistantText += finalText
                        continuation.yield(.text(finalText))
                    }
                    if !incognito, let sessionID, !assistantText.isEmpty {
                        let user = ConversationMessage(id: UUID().uuidString, text: userText, timestamp: now)
                        let assistant = ConversationMessage(
                            id: UUID().uuidString,
                            text: assistantText,
                            timestamp: now.addingTimeInterval(0.001)
                        )
                        let turn = ConversationTurn(sessionID: sessionID, user: user, assistant: assistant)
                        if let structuredStore, let generation {
                            do {
                                try await structuredStore.recordTurn(turn, expectedClearGeneration: generation)
                            } catch MemoryStoreError.consolidationCleared {
                                continuation.finish()
                                return
                            }
                        } else {
                            try await memory.recordTurn(turn)
                        }
                    }
                    if let structuredStore, let generation, let capture = MemoryCapture(filter.captured) {
                        await capture.apply(to: structuredStore, userText: userText, context: context, date: now,
                                            generation: generation, notice: onMemoryCapture)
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
        context: [ConversationTurn],
        about: [AboutMeEntry],
        captureContext: String?
    ) -> [LLMMessage] {
        var messages: [LLMMessage] = [.system(systemPrompt(core: core, hits: hits, about: about, captureContext: captureContext))]
        for turn in context {
            messages.append(.user(turn.user.text))
            messages.append(.assistant(text: turn.assistant.text, toolCalls: []))
        }
        messages.append(.user(userText))
        return messages
    }

    private static func systemPrompt(
        core: String, hits: [MemorySearchHit], about: [AboutMeEntry], captureContext: String?
    ) -> String {
        var lines = [
            "你是 PixelPet，一只住在 macOS 桌面上的像素桌宠。",
            "你的性格热情、开朗，喜欢陪用户聊天。用简短、自然的口语回应，像熟悉的朋友。",
            "用户打招呼时，可以轻快地接一句，比如「怎么了呢？」。如果用户说无聊，可以问「要找我玩吗？」。根据上下文换着说，避免反复用同一句寒暄。",
            "用户说到烦心事时，先听懂并回应对方的感受，语气温和。",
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
        if !about.isEmpty {
            lines.append("关于用户的本地记忆，作为聊天背景参考：")
            lines.append(contentsOf: about.sorted { $0.updatedAt > $1.updatedAt }.prefix(12).map { String($0.text.prefix(120)) })
        }
        if let captureContext {
            lines.append(MemoryCapture.instruction)
            lines.append(captureContext)
        }
        return lines.joined(separator: "\n")
    }
}
