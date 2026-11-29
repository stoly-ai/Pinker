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
    private let transport: LLMTransport
    private var orchestrator: ChatOrchestrator

    init(memoryDirectory: URL, runtimeDirectory: URL, keys: any APIKeyStoreProtocol,
         defaults: UserDefaults = .standard, transport: LLMTransport = .urlSession(), startWatcher: Bool = true) throws {
        self.memoryDirectory = memoryDirectory
        self.runtimeDirectory = runtimeDirectory
        self.transport = transport
        memory = try MarkdownMemoryStore(memoryDirectory: memoryDirectory, runtimeDirectory: runtimeDirectory)
        settings = ModelSettingsModel(keys: keys, defaults: defaults, transport: transport)
        orchestrator = ChatOrchestrator(
            llm: LLMClient(configuration: try settings.configuration(), transport: transport),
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

    func reply(to text: String, incognito: Bool) -> AsyncThrowingStream<LLMOutputChunk, Error> {
        orchestrator.reply(to: text, incognito: incognito)
    }

    func reloadModel() {
        guard let configuration = try? settings.configuration() else { return }
        orchestrator = ChatOrchestrator(
            llm: LLMClient(configuration: configuration, transport: transport),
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
        return MemoryBookModel(store: memory, memoryDirectory: memoryDirectory) { markdown, expectedHash in
            try await memory.updateCoreMemoryByUser(markdown, expectedOriginalHash: expectedHash)
        }
    }

    func pendingSleepEstimate(enabled: Bool, localOnly: Bool, journal: Bool) async throws -> SleepConsolidationEstimate {
        try await makeConsolidator(enabled: enabled, localOnly: localOnly, journal: journal).estimatePendingBatch()
    }

    func consolidateNow(enabled: Bool, localOnly: Bool, journal: Bool) async throws -> SleepConsolidationResult {
        try await makeConsolidator(enabled: enabled, localOnly: localOnly, journal: journal).runNow()
    }

    private func makeConsolidator(enabled: Bool, localOnly: Bool, journal: Bool) throws -> SleepConsolidator {
        let configuration = try settings.configuration()
        let policy = SleepConsolidationPolicy(
            isEnabled: enabled,
            localOllamaOnly: localOnly,
            writeDailyJournal: journal,
            highConfidenceThreshold: 0.8,
            idleThreshold: 10 * 60,
            localModelName: settings.modelName
        )
        return SleepConsolidator(
            store: memory,
            client: LLMClient(configuration: configuration, transport: transport),
            endpoint: configuration.baseURL,
            policy: policy,
            localTransport: transport
        )
    }
}
