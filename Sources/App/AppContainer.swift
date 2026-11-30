import Foundation

enum PixelPetPaths {
    static func memoryDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/PixelPet/Memory", isDirectory: true)
    }

    static func runtimeDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/PixelPet/Runtime", isDirectory: true)
    }
}

@MainActor
final class AppContainer {
    let memoryDirectory: URL
    let runtimeDirectory: URL
    let memory: MarkdownMemoryStore
    let settings: ModelSettingsModel
    let defaults: UserDefaults
    /// 测试注入的传输。生产路径保持 nil，本机整理才走带跳转拦截的会话。
    private let customTransport: LLMTransport?
    private var orchestrator: ChatOrchestrator
    private var consolidating = false

    init(memoryDirectory: URL, runtimeDirectory: URL, keys: any APIKeyStoreProtocol,
         defaults: UserDefaults = .standard, transport: LLMTransport? = nil, startWatcher: Bool = true) throws {
        self.memoryDirectory = memoryDirectory
        self.runtimeDirectory = runtimeDirectory
        self.defaults = defaults
        self.customTransport = transport
        let clientTransport = transport ?? .urlSession()
        memory = try MarkdownMemoryStore(memoryDirectory: memoryDirectory, runtimeDirectory: runtimeDirectory)
        settings = ModelSettingsModel(keys: keys, defaults: defaults, transport: clientTransport)
        orchestrator = ChatOrchestrator(
            llm: LLMClient(configuration: try settings.configuration(), transport: clientTransport),
            router: IntentRouter(),
            memory: memory
        )
        settings.onSaved = { [weak self] in self?.reloadModel() }
        if startWatcher { memory.startExternalChangeWatch() }
    }

    static func live() throws -> AppContainer {
        try AppContainer(
            memoryDirectory: PixelPetPaths.memoryDirectory(),
            runtimeDirectory: PixelPetPaths.runtimeDirectory(),
            keys: KeychainAPIKeyStore.production()
        )
    }

    func reply(
        to text: String,
        incognito: Bool,
        onMemoryCapture: (@Sendable (MemoryCaptureNotice) -> Void)? = nil
    ) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        orchestrator.reply(to: text, incognito: incognito, onMemoryCapture: onMemoryCapture)
    }

    func reloadModel() {
        guard let configuration = try? settings.configuration() else { return }
        orchestrator = ChatOrchestrator(
            llm: LLMClient(configuration: configuration, transport: customTransport ?? .urlSession()),
            router: IntentRouter(),
            memory: memory
        )
    }

    func stopWatching() {
        memory.stopExternalChangeWatch()
    }

    /// 核心印象保存走存储层同一把锁：哈希不一致就拒绝，不再隔一次异步调用后无条件写入。
    func makeMemoryBook() -> MemoryBookModel {
        let memory = memory
        return MemoryBookModel(
            store: memory,
            memoryDirectory: memoryDirectory,
            commitCoreMemory: { markdown, expectedHash in
                try await memory.updateCoreMemoryByUser(markdown, expectedOriginalHash: expectedHash)
            },
            provider: makeMemoryBookProvider()
        )
    }

    func makeMemoryBookProvider() -> MemoryBookDataProvider {
        let store = memory
        return MemoryBookDataProvider(
            loadAboutMe: {
                try await store.listAboutMe().map {
                    AboutMeEntryView(id: $0.id, text: $0.text, category: $0.category.rawValue, updatedAt: $0.updatedAt)
                }
            },
            addAboutMe: { text in
                let saved = try await store.upsertAboutMe(AboutMeEntry(text: text, category: .preference))
                return AboutMeEntryView(id: saved.id, text: saved.text, category: saved.category.rawValue, updatedAt: saved.updatedAt)
            },
            updateAboutMe: { id, text in
                let list = try await store.listAboutMe()
                guard var entry = list.first(where: { $0.id == id }) else { return }
                entry.text = text
                _ = try await store.updateAboutMe(entry, expectedHash: entry.versionHash)
            },
            deleteAboutMe: { id in
                let list = try await store.listAboutMe()
                let hash = list.first(where: { $0.id == id })?.versionHash
                try await store.deleteAboutMe(id: id, expectedHash: hash)
            },
            undoLastConsolidation: {
                try await store.undoLastConsolidation()
            },
            loadTodos: {
                try await store.listTodos().map {
                    TodoItemView(id: $0.id, title: $0.title, dueAt: $0.dueAt, isCompleted: $0.isCompleted)
                }
            },
            addTodo: { title, dueAt in
                let saved = try await store.addTodo(title: title, dueAt: dueAt, createdAt: Date())
                return TodoItemView(id: saved.id, title: saved.title, dueAt: saved.dueAt, isCompleted: saved.isCompleted)
            },
            toggleTodo: { id in
                let list = try await store.listTodos()
                let hash = list.first(where: { $0.id == id })?.versionHash
                _ = try await store.toggleComplete(id: id, expectedHash: hash)
            },
            deleteTodo: { id in
                let list = try await store.listTodos()
                let hash = list.first(where: { $0.id == id })?.versionHash
                try await store.deleteTodo(id: id, expectedHash: hash)
            },
            loadReviewCards: {
                try await store.listReviewCards().map {
                    ReviewCardView(id: $0.id, topic: $0.topic, prompt: $0.question, nextReviewAt: $0.nextReviewAt, mastered: $0.mastered)
                }
            },
            markReviewMastered: { id in
                _ = try await store.markMastered(id: id)
            },
            deleteReviewCard: { id in
                let list = try await store.listReviewCards()
                let hash = list.first(where: { $0.id == id })?.versionHash
                try await store.deleteReviewCard(id: id, expectedHash: hash)
            },
            clearAll: {
                try await store.clearAllMemories()
            },
            loadReadErrors: {
                let errs = await store.structuredMemoryReadErrors()
                return Dictionary(uniqueKeysWithValues: errs.map { ($0.key.rawValue, $0.value) })
            }
        )
    }

    func deleteCapturedMemory(_ notice: MemoryCaptureNotice) async {
        switch notice.kind {
        case .todo:
            try? await memory.deleteTodo(id: notice.id, expectedHash: nil)
        case .reviewCard:
            try? await memory.deleteReviewCard(id: notice.id, expectedHash: nil)
        case .aboutMe:
            try? await memory.deleteAboutMe(id: notice.id, expectedHash: nil)
        @unknown default:
            break
        }
    }

    func pendingSleepEstimate(enabled: Bool, localOnly: Bool, journal: Bool) async throws -> SleepConsolidationEstimate {
        try await makeConsolidator(enabled: enabled, localOnly: localOnly, journal: journal).estimatePendingBatch()
    }

    func consolidateNow(enabled: Bool, localOnly: Bool, journal: Bool) async throws -> SleepConsolidationResult {
        if consolidating { return .busy }
        consolidating = true
        defer { consolidating = false }
        return try await makeConsolidator(enabled: enabled, localOnly: localOnly, journal: journal).runNow()
    }

    func consolidateAutomatically(
        enabled: Bool,
        localOnly: Bool,
        journal: Bool,
        shouldContinue: (@Sendable () async -> Bool)? = nil
    ) async throws -> SleepConsolidationResult {
        if consolidating { return .busy }
        consolidating = true
        defer { consolidating = false }
        return try await makeConsolidator(
            enabled: enabled,
            localOnly: localOnly,
            journal: journal,
            shouldContinue: shouldContinue
        ).runAutomatically()
    }

    private func makeConsolidator(
        enabled: Bool,
        localOnly: Bool,
        journal: Bool,
        shouldContinue: (@Sendable () async -> Bool)? = nil
    ) throws -> SleepConsolidator {
        let configuration = try settings.configuration()
        let policy = SleepConsolidationPolicy(
            isEnabled: enabled,
            localOllamaOnly: localOnly,
            writeDailyJournal: journal,
            highConfidenceThreshold: 0.8,
            idleThreshold: 10 * 60,
            localModelName: settings.modelName
        )
        let baseClient = LLMClient(configuration: configuration, transport: customTransport ?? .urlSession())
        let client: any LLMClientProtocol = shouldContinue.map {
            GuardedLLMClient(base: baseClient, shouldContinue: $0)
        } ?? baseClient
        return SleepConsolidator(
            store: memory,
            client: client,
            endpoint: configuration.baseURL,
            policy: policy,
            localTransport: customTransport
        )
    }
}

private struct GuardedLLMClient: LLMClientProtocol {
    let base: any LLMClientProtocol
    let shouldContinue: @Sendable () async -> Bool

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    guard await shouldContinue() else { throw CancellationError() }
                    for try await chunk in base.stream(request) {
                        try Task.checkCancellation()
                        guard await shouldContinue() else { throw CancellationError() }
                        continuation.yield(chunk)
                    }
                    try Task.checkCancellation()
                    guard await shouldContinue() else { throw CancellationError() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func testConnection() async throws {
        try await base.testConnection()
    }

    func detectLocalOllama() async throws -> URL? {
        try await base.detectLocalOllama()
    }
}
