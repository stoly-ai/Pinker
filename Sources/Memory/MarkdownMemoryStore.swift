import CryptoKit
import Darwin
import Foundation

enum MemoryStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case directoriesNotIsolated
    case pathEscape
    case pinnedBlockInvalid
    case coreMemoryIsRestricted
    case documentNotFound
    case proposalNotFound
    case proposalAlreadyResolved
    case changeNotFound
    case alreadyReverted
    case rollbackConflict
    case invalidDate
    case invalidText
    case versionConflict
    case consolidationCleared

    var description: String {
        switch self {
        case .directoriesNotIsolated: return "记忆目录和运行时目录必须分开"
        case .pathEscape: return "路径越出了记忆目录"
        case .pinnedBlockInvalid: return "MEMORY.md 的用户锁定区缺失或错配"
        case .coreMemoryIsRestricted: return "不能用普通文档接口修改 MEMORY.md"
        case .documentNotFound: return "找不到这篇记忆"
        case .proposalNotFound: return "找不到这条变更提案"
        case .proposalAlreadyResolved: return "这条提案已经处理过"
        case .changeNotFound: return "找不到这次 AI 改动"
        case .alreadyReverted: return "这次 AI 改动已经回滚过"
        case .rollbackConflict: return "这篇内容在 AI 改动之后又被修改了，不能静默覆盖"
        case .invalidDate: return "日期无效"
        case .invalidText: return "文件不是有效的 UTF-8 文本"
        case .versionConflict: return "内容已被修改，请刷新后再试"
        case .consolidationCleared: return "记忆已清空，这次整理停止写回"
        }
    }
}

enum ConsolidationTargetState: Equatable, Sendable {
    case missing
    case pendingCandidate
    case ordinary
}

final class MemorySyncBox: @unchecked Sendable {
    weak var store: MarkdownMemoryStore?
}

/// Markdown 记忆目录。明文和索引分开放，写入先落临时文件再替换。
final class MarkdownMemoryStore: MemoryStoreProtocol, @unchecked Sendable {
    static let pinnedStart = "<!-- USER_PINNED_START -->"
    static let pinnedEnd = "<!-- USER_PINNED_END -->"
    static let summaryStart = "<!-- AI_SUMMARY_START -->"
    static let summaryEnd = "<!-- AI_SUMMARY_END -->"
    static let coreDocumentID = "MEMORY.md"

    static let template = """
    <!-- USER_PINNED_START -->
    <!-- USER_PINNED_END -->

    <!-- AI_SUMMARY_START -->
    <!-- AI_SUMMARY_END -->
    """

    private let memoryRoot: URL
    private let memoryRootHandle: AnchoredRoot
    private let runtimeRoot: URL
    private let database: MemoryIndexDB
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let lock = NSLock()
    private var sessionID: String?
    private var lastActivity: Date?
    private var newSessionStart: (id: String, day: String)?
    private var structuredReadErrors: [StructuredMemoryLane: String] = [:]
    private var selfWrites: [String: WriteFingerprint] = [:]
    private let watcher = MemoryDirectoryWatcher()
    private let syncBox = MemorySyncBox()

    init(
        memoryDirectory: URL,
        runtimeDirectory: URL,
        now: @escaping @Sendable () -> Date = Date.init,
        calendar: Calendar = .current
    ) throws {
        let memory = memoryDirectory.standardizedFileURL
        let runtime = runtimeDirectory.standardizedFileURL
        if Self.nodeIsSymlink(memory) {
            throw MemoryStoreError.pathEscape
        }
        guard Self.directoriesAreIsolated(memory.resolvingSymlinksInPath(), runtime.resolvingSymlinksInPath()) else {
            throw MemoryStoreError.directoriesNotIsolated
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: memory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: runtime, withIntermediateDirectories: true)
        memoryRoot = memory
        runtimeRoot = runtime
        self.now = now
        self.calendar = calendar
        memoryRootHandle = try AnchoredRoot(url: memory)
        database = try MemoryIndexDB.onDisk(at: runtime.appendingPathComponent("index.sqlite"))
        try prepareTree()
        try loadSession()
        for lane in StructuredMemoryLane.allCases { try refreshStructuredIndex(lane) }
        syncBox.store = self
    }

    deinit {
        watcher.stop()
    }

    func startExternalChangeWatch(debounce: TimeInterval = 0.3) {
        syncBox.store = self
        let box = syncBox
        watcher.start(path: memoryRoot.path, debounce: debounce) { url in
            guard let store = box.store else { return }
            Task { try? await store.syncExternalChange(at: url) }
        }
    }

    func stopExternalChangeWatch() {
        watcher.stop()
    }

    func rotateSessionIfIdle(at date: Date, idleTimeout: TimeInterval) async throws -> String {
        try await rotateSessionIfIdle(at: date, idleTimeout: idleTimeout, expectedClearGeneration: nil)
    }

    func rotateSessionIfIdle(at date: Date, idleTimeout: TimeInterval, expectedClearGeneration: Int?) async throws -> String {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            if let sessionID, let lastActivity, date.timeIntervalSince(lastActivity) <= idleTimeout {
                return sessionID
            }
            guard MemoryRanking.isUsable(date) else { throw MemoryStoreError.invalidDate }
            let created = UUID().uuidString
            sessionID = created
            lastActivity = date
            newSessionStart = dayString(date).map { (created, $0) }
            try persistSession()
            return created
        }
    }

    func recentContext(sessionID requested: String, maxTurns: Int, maxTokens: Int) async throws -> [ConversationTurn] {
        try withLock {
            guard maxTurns > 0, maxTokens > 0 else { return [] }
            let turns = try loadTurns(sessionID: requested, limit: maxTurns)
                .sorted { lhs, rhs in
                    if lhs.user.timestamp != rhs.user.timestamp { return lhs.user.timestamp < rhs.user.timestamp }
                    return lhs.user.id < rhs.user.id
                }
            let capped = Array(turns.suffix(maxTurns))
            var chosen: [ConversationTurn] = []
            var used = 0
            for turn in capped.reversed() {
                let cost = ApproxTokenCount.estimate(turn.user.text) + ApproxTokenCount.estimate(turn.assistant.text)
                if used + cost > maxTokens { break }
                used += cost
                chosen.append(turn)
            }
            return chosen.reversed()
        }
    }

    func recordTurn(_ turn: ConversationTurn) async throws {
        try withLock { try recordTurnLocked(turn) }
    }

    func clearGeneration() async throws -> Int {
        try withLock { try database.clearGeneration() }
    }

    func recordTurn(_ turn: ConversationTurn, expectedClearGeneration: Int) async throws {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            try recordTurnLocked(turn)
        }
    }

    func createQuickMemoryCard(from text: String, expectedClearGeneration: Int) async throws -> String {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            return try quickCardLocked(text)
        }
    }

    func saveNote(_ note: MemoryNote) async throws -> String {
        try withLock { try saveNoteLocked(note) }
    }

    func createQuickMemoryCard(from extractedText: String) async throws -> String {
        try withLock { try quickCardLocked(extractedText) }
    }

    func search(_ query: String, limit: Int) async throws -> [MemorySearchHit] {
        try database.search(query, limit: limit, now: now())
    }

    func priorUserMessages(matching topic: String, before date: Date, expectedClearGeneration: Int) async throws -> [String] {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            let hits = try database.search(topic, limit: 20, now: now())
            var byPath: [String: [StoredLine]] = [:]
            var result: [String] = []
            for hit in hits where hit.kind == .sessionTurn {
                guard let ref = try database.lookup(id: hit.documentID), Self.isValidSessionName(ref.path),
                      let messageID = ref.id.split(separator: "#", maxSplits: 1).last else { continue }
                if byPath[ref.path] == nil {
                    byPath[ref.path] = (try? Self.parseLines(readNoFollow(ref.path))) ?? []
                }
                if let line = byPath[ref.path]?.first(where: {
                    $0.messageID == messageID && $0.role == "user" && $0.timestamp < date
                }) {
                    result.append(line.text)
                }
            }
            return result
        }
    }

    func coreMemoryMarkdown() async throws -> String {
        try withLock { try readText(relative: Self.coreDocumentID) }
    }

    func updateCoreMemoryByUser(_ markdown: String) async throws {
        try withLock {
            guard let data = markdown.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            let url = try fileURL(Self.coreDocumentID)
            try atomicWrite(data, to: url)
            try indexMarkdown(relative: Self.coreDocumentID, data: data)
        }
    }

    /// 只有当前 `MEMORY.md` 的 SHA-256 仍等于调用方记下的哈希，才在同一把锁里写回。
    func updateCoreMemoryByUser(_ markdown: String, expectedOriginalHash: String) async throws {
        try withLock {
            let current = try readNoFollow(Self.coreDocumentID)
            let expected = expectedOriginalHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.sha256(current) == expected else { throw MemoryStoreError.rollbackConflict }
            guard let data = markdown.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            let url = try fileURL(Self.coreDocumentID)
            try atomicWrite(data, to: url)
            try indexMarkdown(relative: Self.coreDocumentID, data: data)
        }
    }

    func updateCoreMemorySummaryByAI(_ summaryMarkdown: String) async throws {
        try writeCoreSummary(summaryMarkdown, expectedClearGeneration: nil)
    }

    func updateCoreMemorySummaryByAI(_ summaryMarkdown: String, expectedClearGeneration: Int) async throws {
        try writeCoreSummary(summaryMarkdown, expectedClearGeneration: expectedClearGeneration)
    }

    private func writeCoreSummary(_ summaryMarkdown: String, expectedClearGeneration: Int?) throws {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            let url = try fileURL(Self.coreDocumentID)
            let original = try readNoFollow(Self.coreDocumentID)
            guard let before = String(data: original, encoding: .utf8) else { throw MemoryStoreError.invalidText }
            let updated = try Self.spliceSummary(original, summary: summaryMarkdown)
            try atomicWrite(updated, to: url)
            try indexMarkdown(relative: Self.coreDocumentID, data: updated)
            let summaryBytes = try Self.summaryRegion(updated)
            let hadSummary = (try? Self.summaryRange(original)) != nil
            let marker = hadSummary ? "summary:" : "summary-new:"
            try database.insertAIChange(
                StoredAIChange(
                    id: UUID().uuidString,
                    documentID: Self.coreDocumentID,
                    action: "summary",
                    beforeMarkdown: before,
                    createdAt: try timestamp(),
                    fingerprint: marker + Self.sha256(summaryBytes)
                )
            )
        }
    }

    func documentMarkdown(id: String) async throws -> String {
        try withLock {
            if id == Self.coreDocumentID { return try readText(relative: id) }
            guard let ref = try database.lookup(id: id) else { throw MemoryStoreError.documentNotFound }
            if ref.path.hasSuffix(".jsonl") || StructuredMemoryLane.contains(ref.path) { return ref.content }
            return try readText(relative: ref.path)
        }
    }

    func updateDocumentMarkdown(id: String, markdown: String) async throws {
        try await updateDocumentMarkdown(id: id, markdown: markdown, expectedHash: nil)
    }

    func documentVersionHash(id: String) async throws -> String {
        try withLock {
            guard let ref = try database.lookup(id: id) else { throw MemoryStoreError.documentNotFound }
            return Self.sha256(try readNoFollow(ref.path))
        }
    }

    func updateDocumentMarkdown(id: String, markdown: String, expectedHash: String?) async throws {
        try withLock {
            if id == Self.coreDocumentID { throw MemoryStoreError.coreMemoryIsRestricted }
            guard let ref = try database.lookup(id: id) else { throw MemoryStoreError.documentNotFound }
            if ref.path == Self.coreDocumentID {
                throw MemoryStoreError.coreMemoryIsRestricted
            }
            guard !StructuredMemoryLane.contains(ref.path) else { throw MemoryStoreError.invalidText }
            if let expectedHash, Self.sha256(try readNoFollow(ref.path)) != expectedHash {
                throw MemoryStoreError.versionConflict
            }
            guard let data = markdown.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            if ref.path.hasSuffix(".jsonl") {
                try replaceSessionText(path: ref.path, messageID: id, markdown: markdown)
                return
            }
            let url = try fileURL(ref.path)
            try atomicWrite(data, to: url)
            try indexMarkdown(relative: ref.path, data: data)
        }
    }

    func syncExternalChange(at url: URL) async throws {
        try withLock { try syncLocked(url) }
    }

    func rebuildIndex() async throws {
        try withLock {
            let preserved = try database.invalidationStamps()
            try database.removeAllDocuments()
            try scanFiles(preservedInvalidAt: preserved)
            for lane in StructuredMemoryLane.allCases { try refreshStructuredIndex(lane) }
            try database.rebuild()
        }
    }

    func clearAllMemories() async throws {
        try withLock {
            try database.removeProposalsChangesAndWatermark()
            let fileManager = FileManager.default
            try AnchoredFiles.clearDirectory(rootFD: memoryRootHandle.fd)
            structuredReadErrors.removeAll()
            try prepareTree()
            try database.removeAllDocuments()
            try database.rebuild()
            sessionID = nil
            lastActivity = nil
            newSessionStart = nil
            selfWrites.removeAll()
            let state = runtimeRoot.appendingPathComponent("session-state.json")
            if fileManager.fileExists(atPath: state.path) {
                try fileManager.removeItem(at: state)
            }
        }
    }

    func distillationWatermark() async throws -> MemoryDistillationWatermark? {
        try database.distillationWatermark()
    }

    func setDistillationWatermark(_ watermark: MemoryDistillationWatermark) async throws {
        guard MemoryRanking.isUsable(now()) else { throw MemoryStoreError.invalidDate }
        try database.setDistillationWatermark(watermark)
    }

    /// 按时间正序返回水位之后的对话。定位用消息编号和内容哈希，不看文件里的行号。
    func turnsPendingConsolidation() async throws -> [ConsolidationTurn] {
        try withLock {
            let turns = try chronologicalTurns()
            guard let mark = try database.distillationWatermark() else { return turns }
            if let index = turns.firstIndex(where: { $0.turn.user.id == mark.messageID && $0.contentHash == mark.contentHash }) {
                return Array(turns.dropFirst(index + 1))
            }
            if let index = turns.firstIndex(where: { $0.turn.user.id == mark.messageID }) {
                return Array(turns.dropFirst(index))
            }
            let processed = try database.consolidationProcessedIDs()
            return turns.filter { !processed.contains($0.turn.user.id) }
        }
    }

    func rememberConsolidatedMessages(_ ids: [String]) async throws {
        try database.rememberConsolidationProcessed(ids)
    }

    func pendingConsolidationData() async throws -> Data? {
        try database.pendingConsolidationData()
    }

    func savePendingConsolidation(_ data: Data, expectedClearGeneration: Int) async throws {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            try database.savePendingConsolidation(data, expectedClearGeneration: expectedClearGeneration)
        }
    }

    func finishConsolidation(processedIDs: [String], watermark: MemoryDistillationWatermark, expectedClearGeneration: Int) async throws {
        guard MemoryRanking.isUsable(now()) else { throw MemoryStoreError.invalidDate }
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            try database.finishConsolidation(processedIDs: processedIDs, watermark: watermark, expectedClearGeneration: expectedClearGeneration)
        }
    }

    func discardPendingConsolidation() async throws {
        try database.discardPendingConsolidation()
    }

    func consolidationClearGeneration() async throws -> Int {
        try database.clearGeneration()
    }

    func consolidationTargetState(_ id: String) async throws -> ConsolidationTargetState {
        try withLock {
            guard let ref = try database.lookup(id: id) else { return .missing }
            guard ref.path.hasSuffix(".md") else { return .ordinary }
            guard let data = try? readNoFollow(ref.path),
                  let text = String(data: data, encoding: .utf8) else { return .missing }
            if Self.frontmatterValue("proposal_status", in: text) == "pending" {
                return .pendingCandidate
            }
            return .ordinary
        }
    }

    func consolidationProcessedMessageIDs() async throws -> Set<String> {
        try database.consolidationProcessedIDs()
    }

    func hasPendingConsolidationJob() async throws -> Bool {
        try database.pendingConsolidationData() != nil
    }

    func consolidationCardCatalog() async throws -> [ConsolidationCardRef] {
        try withLock {
            var cards: [ConsolidationCardRef] = []
            let folders = try AnchoredFiles.childNames(rootFD: memoryRootHandle.fd, relative: "memories")
            for folder in folders where !Self.shouldIgnoreName(folder) {
                let relative = "memories/\(folder)"
                if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: relative) { continue }
                guard AnchoredFiles.isDirectory(rootFD: memoryRootHandle.fd, relative: relative) else { continue }
                let names = try AnchoredFiles.childNames(rootFD: memoryRootHandle.fd, relative: relative)
                for name in names where name.hasSuffix(".md") && !Self.shouldIgnoreName(name) {
                    let path = "\(relative)/\(name)"
                    if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: path) { continue }
                    guard try isActiveOrdinaryMemoryCardLocked(path) else { continue }
                    guard let data = try? readNoFollow(path),
                          let text = String(data: data, encoding: .utf8) else { continue }
                    let title = Self.frontmatterValue("title", in: text) ?? name
                    cards.append(ConsolidationCardRef(documentID: path, title: title))
                }
            }
            return cards
        }
    }

    func applyHighConfidenceCard(
        existingDocumentID: String?,
        category: String,
        title: String,
        body: String,
        stableKey: String? = nil
    ) async throws -> String {
        try writeHighConfidenceCard(
            existingDocumentID: existingDocumentID,
            category: category,
            title: title,
            body: body,
            stableKey: stableKey,
            expectedClearGeneration: nil
        )
    }

    func applyHighConfidenceCard(
        existingDocumentID: String?,
        category: String,
        title: String,
        body: String,
        stableKey: String? = nil,
        expectedClearGeneration: Int
    ) async throws -> String {
        try writeHighConfidenceCard(
            existingDocumentID: existingDocumentID,
            category: category,
            title: title,
            body: body,
            stableKey: stableKey,
            expectedClearGeneration: expectedClearGeneration
        )
    }

    private func writeHighConfidenceCard(
        existingDocumentID: String?,
        category: String,
        title: String,
        body: String,
        stableKey: String?,
        expectedClearGeneration: Int?
    ) throws -> String {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            let allowed = ["preferences", "plans", "thoughts", "life"]
            if let existingDocumentID {
                try rewriteCard(existingDocumentID, category: category, title: title, body: body)
                return existingDocumentID
            }
            guard allowed.contains(category) else { throw MemoryStoreError.invalidText }
            let key = stableKey.flatMap(Self.safeStableKey) ?? Self.shortID()
            let relative = "memories/\(category)/\(key).md"
            if AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: relative) {
                try rewriteCard(relative, category: category, title: title, body: body)
                return relative
            }
            let created = try timestamp()
            let text = frontmatter(id: relative, title: title, tags: [category], created: created, extra: []) + body
            guard let data = text.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            try AnchoredFiles.replaceFile(rootFD: memoryRootHandle.fd, relative: relative, data: data)
            noteSelfWrite(relative: relative, data: data)
            try indexMarkdown(relative: relative, data: data)
            return relative
        }
    }

    /// 低把握替换先写成失效的候选卡，批准前不会出现在搜索里。
    func stageReplacementCard(category: String, title: String, body: String, stableKey: String) async throws -> String {
        try stageReplacementLocked(category: category, title: title, body: body, stableKey: stableKey, expectedClearGeneration: nil)
    }

    func stageReplacementCard(
        category: String,
        title: String,
        body: String,
        stableKey: String,
        expectedClearGeneration: Int
    ) async throws -> String {
        try stageReplacementLocked(
            category: category,
            title: title,
            body: body,
            stableKey: stableKey,
            expectedClearGeneration: expectedClearGeneration
        )
    }

    private func stageReplacementLocked(
        category: String,
        title: String,
        body: String,
        stableKey: String,
        expectedClearGeneration: Int?
    ) throws -> String {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            let allowed = ["preferences", "plans", "thoughts", "life"]
            guard allowed.contains(category), let key = Self.safeStableKey(stableKey) else {
                throw MemoryStoreError.invalidText
            }
            let relative = "memories/\(category)/pending-\(key).md"
            let created = try timestamp()
            var extra = [("proposal_status", "pending")]
            if let stamp = Self.formatDate(created) {
                extra.append(("invalid_at", stamp))
            }
            let text = frontmatter(id: relative, title: title, tags: [category], created: created, extra: extra) + body
            guard let data = text.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            try AnchoredFiles.replaceFile(rootFD: memoryRootHandle.fd, relative: relative, data: data)
            noteSelfWrite(relative: relative, data: data)
            try indexMarkdown(relative: relative, data: data)
            return relative
        }
    }

    func writeConsolidationJournal(day: String, body: String) async throws -> String {
        try writeJournal(day: day, body: body, expectedClearGeneration: nil)
    }

    func writeConsolidationJournal(day: String, body: String, expectedClearGeneration: Int) async throws -> String {
        try writeJournal(day: day, body: body, expectedClearGeneration: expectedClearGeneration)
    }

    private func writeJournal(day: String, body: String, expectedClearGeneration: Int?) throws -> String {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            guard day.count == 10, let created = Self.parseDay(day) else { throw MemoryStoreError.invalidDate }
            let relative = "journal/\(day).md"
            let text = frontmatter(id: relative, title: "日记 \(day)", tags: ["日记"], created: created, extra: []) + body
            guard let data = text.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            try AnchoredFiles.replaceFile(rootFD: memoryRootHandle.fd, relative: relative, data: data)
            noteSelfWrite(relative: relative, data: data)
            try indexMarkdown(relative: relative, data: data)
            return relative
        }
    }

    func submitProposal(action: MemoryProposalAction, reason: String) async throws -> MemoryChangeProposal {
        try fileProposal(action: action, reason: reason, expectedClearGeneration: nil)
    }

    func submitProposal(action: MemoryProposalAction, reason: String, expectedClearGeneration: Int) async throws -> MemoryChangeProposal {
        try fileProposal(action: action, reason: reason, expectedClearGeneration: expectedClearGeneration)
    }

    private func fileProposal(action: MemoryProposalAction, reason: String, expectedClearGeneration: Int?) throws -> MemoryChangeProposal {
        try withLock {
            try requireClearGeneration(expectedClearGeneration)
            let proposal = MemoryChangeProposal(
                id: UUID().uuidString,
                action: action,
                reason: reason,
                createdAt: try timestamp(),
                status: .pending
            )
            try database.insertProposal(proposal)
            return proposal
        }
    }

    func proposals(status: MemoryProposalStatus?, limit: Int) async throws -> [MemoryChangeProposal] {
        try database.listProposals(status: status, limit: limit)
    }

    func resolveProposal(id: String, decision: MemoryProposalDecision) async throws -> MemoryChangeProposal {
        try withLock {
            guard let current = try database.proposal(id: id) else { throw MemoryStoreError.proposalNotFound }
            guard current.status == .pending else { throw MemoryStoreError.proposalAlreadyResolved }
            let approved: Bool
            switch decision {
            case .approve:
                approved = true
            case .reject:
                approved = false
            }
            if approved {
                try apply(current)
            } else {
                try markRejectedCandidate(current)
            }
            let status: MemoryProposalStatus = approved ? .approved : .rejected
            try database.setProposalStatus(id: id, status: status)
            return MemoryChangeProposal(
                id: current.id,
                action: current.action,
                reason: current.reason,
                createdAt: current.createdAt,
                status: status
            )
        }
    }

    func recentAIChanges(limit: Int) async throws -> [MemoryRollbackSnapshot] {
        try database.recentAIChanges(limit: limit).map { change in
            MemoryRollbackSnapshot(
                changeID: change.id,
                documentID: change.documentID,
                beforeMarkdown: change.beforeMarkdown,
                createdAt: change.createdAt,
                revertedAt: change.revertedAt
            )
        }
    }

    func rollbackAIChange(id: String) async throws {
        try withLock {
            guard let change = try database.aiChange(id: id) else { throw MemoryStoreError.changeNotFound }
            if change.revertedAt != nil { throw MemoryStoreError.alreadyReverted }
            if change.action == "summary" || change.documentID == Self.coreDocumentID {
                try rollbackCoreSummary(change)
                return
            }
            guard let ref = try database.lookup(id: change.documentID) else { throw MemoryStoreError.documentNotFound }
            if ref.path == Self.coreDocumentID || ref.id == Self.coreDocumentID {
                throw MemoryStoreError.coreMemoryIsRestricted
            }
            guard let data = change.beforeMarkdown.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            guard let expected = change.fingerprint else { throw MemoryStoreError.rollbackConflict }
            if currentFingerprint(ref.path) != expected {
                throw MemoryStoreError.rollbackConflict
            }
            let url = try fileURL(ref.path)
            try atomicWrite(data, to: url)
            if ref.path.hasSuffix(".jsonl") {
                try indexSession(relative: ref.path, data: data)
            } else {
                try indexMarkdown(relative: ref.path, data: data)
            }
            try database.setInvalidAt(id: ref.id, date: nil)
            try database.markAIChangeReverted(id: id, at: try timestamp())
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func requireClearGeneration(_ expected: Int?) throws {
        guard let expected else { return }
        let current = try database.clearGeneration()
        if current != expected { throw MemoryStoreError.consolidationCleared }
    }

    /// 只有 memories/ 下、文件头和索引都没有待审或失效标记的普通记忆卡可以原地更新。
    private func isActiveOrdinaryMemoryCardLocked(_ relative: String) throws -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == "memories" else { return false }
        guard ["preferences", "plans", "thoughts", "life"].contains(parts[1]) else { return false }
        guard parts[2].hasSuffix(".md"), !relative.contains("..") else { return false }
        if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: relative) { return false }
        guard AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: relative) else { return false }
        guard let data = try? readNoFollow(relative),
              let text = String(data: data, encoding: .utf8) else { return false }
        let status = Self.frontmatterValue("proposal_status", in: text)
        if status == "pending" || status == "rejected" { return false }
        if let invalid = Self.frontmatterValue("invalid_at", in: text), !invalid.isEmpty { return false }
        if let indexed = try database.lookup(id: relative), indexed.invalidAt != nil { return false }
        return true
    }

    /// 造出旧版「只在索引里失效、文件头没写」的卡片。正式失效路径会尽量同时写文件头。
    func markIndexInvalidWithoutFile(id: String, at date: Date) async throws {
        try database.setInvalidAt(id: id, date: date)
    }

    func isActiveOrdinaryMemoryCard(_ id: String) async throws -> Bool {
        try withLock { try isActiveOrdinaryMemoryCardLocked(id) }
    }

    private func timestamp() throws -> Date {
        let date = now()
        guard MemoryRanking.isUsable(date) else { throw MemoryStoreError.invalidDate }
        return date
    }

    func withStructuredMemory<T>(generation: Int? = nil, _ body: () throws -> T) throws -> T {
        try withLock {
            try requireClearGeneration(generation)
            return try body()
        }
    }

    func loadStructured<T: Decodable>(_ lane: StructuredMemoryLane, default empty: T) throws -> T {
        let path = lane.rawValue
        guard AnchoredFiles.nodeExists(rootFD: memoryRootHandle.fd, relative: path) else { return empty }
        return try JSONDecoder().decode(T.self, from: readNoFollow(path))
    }

    func saveStructured<T: Encodable>(_ value: T, lane: StructuredMemoryLane, documents: [MemoryDocument]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        let path = lane.rawValue
        let fd = memoryRootHandle.fd
        guard !AnchoredFiles.nodeExists(rootFD: fd, relative: path) ||
              AnchoredFiles.regularExists(rootFD: fd, relative: path) else { throw MemoryStoreError.pathEscape }
        let previous = try AnchoredFiles.regularExists(rootFD: fd, relative: path) ? readNoFollow(path) : nil
        try AnchoredFiles.replaceFile(rootFD: fd, relative: path, data: data)
        do {
            try database.replaceDocuments(path: path, documents: documents)
        } catch {
            if let previous {
                try AnchoredFiles.replaceFile(rootFD: fd, relative: path, data: previous)
            } else if unlinkat(fd, path, 0) != 0 {
                throw MemoryStoreError.pathEscape
            }
            throw error
        }
    }

    /// A damaged file stays on disk. The UI can read this status separately from the lane's contents.
    func structuredMemoryReadErrors() async -> [StructuredMemoryLane: String] {
        withLock { structuredReadErrors }
    }

    private func refreshStructuredIndex(_ lane: StructuredMemoryLane) throws {
        let documents: [MemoryDocument]
        do {
            documents = try structuredDocuments(lane)
        } catch {
            try database.removeDocuments(path: lane.rawValue)
            structuredReadErrors[lane] = "无法读取 \(lane.rawValue)。原文件已保留，可修复文件或清空记忆。"
            return
        }
        try database.replaceDocuments(path: lane.rawValue, documents: documents)
        structuredReadErrors.removeValue(forKey: lane)
    }

    private func prepareTree() throws {
        for relative in [
            "sessions",
            "memories/preferences",
            "memories/plans",
            "memories/thoughts",
            "memories/life",
            "notes",
            "journal",
        ] {
            try AnchoredFiles.createDirectory(rootFD: memoryRootHandle.fd, relative: relative)
        }
        let core = try fileURL(Self.coreDocumentID)
        if !AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: Self.coreDocumentID) {
            guard let data = Self.template.data(using: .utf8) else { throw MemoryStoreError.invalidText }
            try atomicWrite(data, to: core)
        }
    }

    private func recordTurnLocked(_ turn: ConversationTurn) throws {
        guard MemoryRanking.isUsable(turn.user.timestamp), MemoryRanking.isUsable(turn.assistant.timestamp) else {
            throw MemoryStoreError.invalidDate
        }
        guard Self.safeMessageID(turn.user.id), Self.safeMessageID(turn.assistant.id) else {
            throw MemoryStoreError.pathEscape
        }
        guard let day = dayString(turn.user.timestamp) else { throw MemoryStoreError.invalidDate }
        if let start = newSessionStart, start.id == turn.sessionID, day < start.day {
            newSessionStart = (start.id, day)
        }
        let relative = "sessions/\(day).jsonl"
        let url = try fileURL(relative)
        var existing = Data()
        if AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: relative) {
            existing = try readNoFollow(relative)
        }
        var appended = existing
        appended.append(try lineData(turn.user, role: "user", sessionID: turn.sessionID))
        appended.append(try lineData(turn.assistant, role: "assistant", sessionID: turn.sessionID))
        try atomicWrite(appended, to: url)
        let userLine = try storedLine(turn.user, role: "user", sessionID: turn.sessionID)
        let assistantLine = try storedLine(turn.assistant, role: "assistant", sessionID: turn.sessionID)
        try upsertTurn(relative: relative, user: userLine, assistant: assistantLine)
        sessionID = turn.sessionID
        let activity = max(turn.user.timestamp, turn.assistant.timestamp)
        if lastActivity == nil || activity > (lastActivity ?? activity) {
            lastActivity = activity
        }
        try persistSession()
    }

    private func saveNoteLocked(_ note: MemoryNote) throws -> String {
        let created = try timestamp()
        guard let day = dayString(created) else { throw MemoryStoreError.invalidDate }
        let relative = "notes/\(day)-\(slug(note.title))-\(Self.shortID()).md"
        let text = frontmatter(
            id: relative,
            title: note.title,
            tags: note.tags,
            created: created,
            extra: []
        ) + note.body
        guard let data = text.data(using: .utf8) else { throw MemoryStoreError.invalidText }
        try atomicWrite(data, to: try fileURL(relative))
        try indexMarkdown(relative: relative, data: data)
        return relative
    }

    private func quickCardLocked(_ text: String) throws -> String {
        let created = try timestamp()
        guard let day = dayString(created) else { throw MemoryStoreError.invalidDate }
        let title = String(text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text).prefix(24)
        let relative = "memories/thoughts/\(day)-\(slug(String(title)))-\(Self.shortID()).md"
        let body = frontmatter(
            id: relative,
            title: String(title),
            tags: ["待归并"],
            created: created,
            extra: [("status", "pending-merge")]
        ) + text
        guard let data = body.data(using: .utf8) else { throw MemoryStoreError.invalidText }
        try atomicWrite(data, to: try fileURL(relative))
        try indexMarkdown(relative: relative, data: data)
        return relative
    }

    private func syncLocked(_ url: URL) throws {
        let lookup = Self.existingParentForm(of: url)
        if Self.shouldIgnore(lookup) { return }
        guard isInside(lookup), let relative = relativePath(of: lookup) else { return }
        if let lane = StructuredMemoryLane(rawValue: relative) {
            try refreshStructuredIndex(lane)
            return
        }
        pruneSelfWrites()
        if !AnchoredFiles.nodeExists(rootFD: memoryRootHandle.fd, relative: relative) {
            selfWrites.removeValue(forKey: relative)
            try database.removeDocuments(path: relative)
            try removeMissingDocuments()
            return
        }
        if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: relative) { return }
        if AnchoredFiles.isDirectory(rootFD: memoryRootHandle.fd, relative: relative) {
            try removeMissingDocuments()
            return
        }
        let data: Data
        do {
            data = try readNoFollow(relative)
        } catch {
            return
        }
        if consumeSelfWrite(relative: relative, data: data) { return }
        if relative.hasSuffix(".jsonl") {
            try indexSession(relative: relative, data: data)
        } else if relative.hasSuffix(".md") {
            try indexMarkdown(relative: relative, data: data)
        }
    }

    private func removeMissingDocuments() throws {
        for path in try database.paths() {
            if !AnchoredFiles.nodeExists(rootFD: memoryRootHandle.fd, relative: path) {
                try database.removeDocuments(path: path)
            }
        }
    }

    private func apply(_ proposal: MemoryChangeProposal) throws {
        let target: String
        let action: String
        let removeFile: Bool
        var distinctReplacement: String?
        switch proposal.action {
        case .delete(let targetDocumentID):
            target = targetDocumentID
            action = "delete"
            removeFile = true
        case .supersede(let targetDocumentID, let replacementDocumentID):
            target = targetDocumentID
            action = "supersede"
            removeFile = false
            distinctReplacement = replacementDocumentID == targetDocumentID ? nil : replacementDocumentID
        case .merge(let targetDocumentID, let replacementDocumentID):
            target = targetDocumentID
            action = "merge"
            removeFile = false
            distinctReplacement = replacementDocumentID == targetDocumentID ? nil : replacementDocumentID
        }
        if target == Self.coreDocumentID || target.hasPrefix("\(Self.coreDocumentID)#") {
            throw MemoryStoreError.coreMemoryIsRestricted
        }
        guard let ref = try database.lookup(id: target) else { return }
        if ref.path == Self.coreDocumentID || ref.id == Self.coreDocumentID {
            throw MemoryStoreError.coreMemoryIsRestricted
        }
        if let replacement = distinctReplacement {
            try activateReplacement(replacement, target: ref, action: action)
            return
        }
        let snapshot = (try? readText(relative: ref.path)) ?? ref.content
        if ref.kind == .sessionTurn || ref.path.hasSuffix(".jsonl") {
            let fingerprint = try deleteSessionTurn(ref, removeFile: removeFile)
            try database.insertAIChange(
                StoredAIChange(
                    id: UUID().uuidString,
                    documentID: target,
                    action: action,
                    beforeMarkdown: snapshot,
                    createdAt: try timestamp(),
                    fingerprint: fingerprint
                )
            )
            return
        }
        let when = try timestamp()
        let fingerprint: String
        if removeFile {
            if AnchoredFiles.nodeExists(rootFD: memoryRootHandle.fd, relative: ref.path),
               !AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: ref.path) {
                let url = try fileURL(ref.path)
                try FileManager.default.removeItem(at: url)
            }
            fingerprint = Self.absentFingerprint
            try database.setInvalidAt(id: target, date: when)
        } else {
            fingerprint = try persistInvalidation(ref, at: when)
        }
        try database.insertAIChange(
            StoredAIChange(
                id: UUID().uuidString,
                documentID: target,
                action: action,
                beforeMarkdown: snapshot,
                createdAt: when,
                fingerprint: fingerprint
            )
        )
    }

    /// 失效尽量写进文件头。写不进去时仍保留索引里的失效时间，避免旧卡被重新搜到。
    private func persistInvalidation(_ ref: StoredDocumentRef, at when: Date) throws -> String {
        let original = currentFingerprint(ref.path)
        let canWrite = ref.path.hasSuffix(".md")
            && !AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: ref.path)
            && AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: ref.path)
        if canWrite {
            do {
                let data = try proposalBytes(relative: ref.path, status: nil, invalidAt: when, clearInvalid: false)
                try writeAnchored(relative: ref.path, data: data)
                return Self.sha256(data)
            } catch {
                try database.setInvalidAt(id: ref.id, date: when)
                return original
            }
        }
        try database.setInvalidAt(id: ref.id, date: when)
        return original
    }

    private func rewriteCard(_ relative: String, category: String, title: String, body: String) throws {
        guard relative.hasPrefix("memories/"),
              !relative.contains(".."),
              relative != Self.coreDocumentID else {
            throw MemoryStoreError.pathEscape
        }
        guard AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: relative) else {
            throw MemoryStoreError.documentNotFound
        }
        guard try isActiveOrdinaryMemoryCardLocked(relative) else {
            throw MemoryStoreError.pathEscape
        }
        let before = try readNoFollow(relative)
        guard let beforeText = String(data: before, encoding: .utf8) else { throw MemoryStoreError.invalidText }
        let parsedCreated = Self.frontmatterValue("created", in: beforeText).flatMap(Self.parseDate)
        let created = try parsedCreated ?? timestamp()
        let text = frontmatter(id: relative, title: title, tags: [category], created: created, extra: []) + body
        guard let data = text.data(using: .utf8) else { throw MemoryStoreError.invalidText }
        try database.insertAIChange(
            StoredAIChange(
                id: UUID().uuidString,
                documentID: relative,
                action: "update",
                beforeMarkdown: beforeText,
                createdAt: try timestamp(),
                fingerprint: Self.sha256(data)
            )
        )
        try AnchoredFiles.replaceFile(rootFD: memoryRootHandle.fd, relative: relative, data: data)
        noteSelfWrite(relative: relative, data: data)
        try indexMarkdown(relative: relative, data: data)
    }

    private func activateReplacement(_ replacement: String, target: StoredDocumentRef, action: String) throws {
        guard replacement != Self.coreDocumentID, !replacement.hasPrefix("\(Self.coreDocumentID)#") else {
            throw MemoryStoreError.coreMemoryIsRestricted
        }
        guard let replacementRef = try database.lookup(id: replacement) else {
            throw MemoryStoreError.documentNotFound
        }
        try requirePendingCandidate(replacement)
        if replacementRef.path == Self.coreDocumentID || replacementRef.id == Self.coreDocumentID {
            throw MemoryStoreError.coreMemoryIsRestricted
        }
        let snapshot = (try? readText(relative: target.path)) ?? target.content
        let when = try timestamp()
        if target.path.hasSuffix(".md"), replacement.hasSuffix(".md") {
            let targetData = try proposalBytes(relative: target.path, status: nil, invalidAt: when, clearInvalid: false)
            try database.insertAIChange(
                StoredAIChange(
                    id: UUID().uuidString,
                    documentID: target.id,
                    action: action,
                    beforeMarkdown: snapshot,
                    createdAt: when,
                    fingerprint: Self.sha256(targetData)
                )
            )
            try writeAnchored(relative: target.path, data: targetData)
            let approved = try proposalBytes(relative: replacement, status: "approved", invalidAt: nil, clearInvalid: true)
            try writeAnchored(relative: replacement, data: approved)
            return
        }
        try database.insertAIChange(
            StoredAIChange(
                id: UUID().uuidString,
                documentID: target.id,
                action: action,
                beforeMarkdown: snapshot,
                createdAt: when,
                fingerprint: currentFingerprint(target.path)
            )
        )
        try database.setInvalidAt(id: replacement, date: nil)
        try database.setInvalidAt(id: target.id, date: when)
    }

    private func markRejectedCandidate(_ proposal: MemoryChangeProposal) throws {
        let replacement: String
        let target: String
        switch proposal.action {
        case .delete:
            return
        case .supersede(let targetID, let replacementID), .merge(let targetID, let replacementID):
            target = targetID
            replacement = replacementID
        }
        guard replacement != target, !replacement.isEmpty, replacement.hasSuffix(".md") else { return }
        guard AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: replacement) else { return }
        guard try isPendingCandidateFile(replacement) else { return }
        let data = try proposalBytes(relative: replacement, status: "rejected", invalidAt: try timestamp(), clearInvalid: false)
        try writeAnchored(relative: replacement, data: data)
    }

    private func requirePendingCandidate(_ relative: String) throws {
        guard try isPendingCandidateFile(relative) else { throw MemoryStoreError.rollbackConflict }
    }

    private func isPendingCandidateFile(_ relative: String) throws -> Bool {
        guard relative.hasSuffix(".md") else { return false }
        guard AnchoredFiles.regularExists(rootFD: memoryRootHandle.fd, relative: relative) else { return false }
        let data = try readNoFollow(relative)
        guard let text = String(data: data, encoding: .utf8) else { throw MemoryStoreError.invalidText }
        return Self.frontmatterValue("proposal_status", in: text) == "pending"
    }

    private func proposalBytes(relative: String, status: String?, invalidAt: Date?, clearInvalid: Bool) throws -> Data {
        let original = try readNoFollow(relative)
        guard let text = String(data: original, encoding: .utf8) else { throw MemoryStoreError.invalidText }
        var fields: [String: String] = [:]
        if let status { fields["proposal_status"] = status }
        if let invalidAt {
            guard let stamp = Self.formatDate(invalidAt) else { throw MemoryStoreError.invalidDate }
            fields["invalid_at"] = stamp
        }
        let updated = Self.replacingFrontmatter(text, set: fields, remove: clearInvalid ? ["invalid_at"] : [])
        guard let data = updated.data(using: .utf8) else { throw MemoryStoreError.invalidText }
        return data
    }

    private func writeAnchored(relative: String, data: Data) throws {
        try AnchoredFiles.replaceFile(rootFD: memoryRootHandle.fd, relative: relative, data: data)
        noteSelfWrite(relative: relative, data: data)
        try indexMarkdown(relative: relative, data: data)
    }

    private static func safeStableKey(_ key: String) -> String? {
        guard !key.isEmpty, key.count <= 64, key.allSatisfy({ $0.isHexDigit }) else { return nil }
        return key
    }

    private func deleteSessionTurn(_ ref: StoredDocumentRef, removeFile: Bool) throws -> String {
        if !removeFile {
            try database.setInvalidAt(id: ref.id, date: try timestamp())
            return currentFingerprint(ref.path)
        }
        let marker = ref.id.split(separator: "#").last.map(String.init) ?? ref.id
        let lines = Self.rawLines(try readNoFollow(ref.path))
        let matches = lines.indices.filter { Self.rawSessionFields(lines[$0])?.messageID == marker }
        guard matches.count == 1, let index = matches.first else { throw MemoryStoreError.documentNotFound }
        var drop: Set<Int> = [index]
        if let user = Self.rawSessionFields(lines[index]),
           user.role == "user",
           index + 1 < lines.count,
           let assistant = Self.rawSessionFields(lines[index + 1]),
           assistant.role == "assistant",
           assistant.sessionID == user.sessionID {
            drop.insert(index + 1)
        }
        let output = lines.enumerated().reduce(into: Data()) { partial, item in
            if !drop.contains(item.offset) { partial.append(item.element) }
        }
        if output.isEmpty {
            if AnchoredFiles.nodeExists(rootFD: memoryRootHandle.fd, relative: ref.path) {
                try FileManager.default.removeItem(at: try fileURL(ref.path))
            }
            try database.setInvalidAt(id: ref.id, date: try timestamp())
            return Self.absentFingerprint
        }
        try atomicWrite(output, to: try fileURL(ref.path))
        try database.setInvalidAt(id: ref.id, date: try timestamp())
        return Self.sha256(output)
    }

    private func rollbackCoreSummary(_ change: StoredAIChange) throws {
        guard let expected = change.fingerprint else { throw MemoryStoreError.rollbackConflict }
        let current = try readNoFollow(Self.coreDocumentID)
        guard let before = change.beforeMarkdown.data(using: .utf8) else { throw MemoryStoreError.invalidText }
        let restored: Data
        if expected.hasPrefix("summary-new:") {
            let currentSummary = try Self.summaryRegion(current)
            guard expected == "summary-new:\(Self.sha256(currentSummary))" else {
                throw MemoryStoreError.rollbackConflict
            }
            let stripped = try Self.removeFirstSummary(current)
            guard try Self.pinnedSkeleton(stripped) == Self.pinnedSkeleton(before) else {
                throw MemoryStoreError.rollbackConflict
            }
            let pinned = try Self.pinnedRange(current)
            guard stripped.count >= pinned.upperBound, Data(stripped[pinned]) == Data(current[pinned]) else {
                throw MemoryStoreError.pinnedBlockInvalid
            }
            restored = stripped
        } else if expected.hasPrefix("summary:") {
            let currentSummary = try Self.summaryRegion(current)
            guard expected == "summary:\(Self.sha256(currentSummary))" else {
                throw MemoryStoreError.rollbackConflict
            }
            guard try Self.skeleton(current) == Self.skeleton(before) else {
                throw MemoryStoreError.rollbackConflict
            }
            restored = try Self.spliceSummary(current, summary: try Self.summaryInnerText(before))
        } else {
            throw MemoryStoreError.rollbackConflict
        }
        try atomicWrite(restored, to: try fileURL(Self.coreDocumentID))
        try indexMarkdown(relative: Self.coreDocumentID, data: restored)
        try database.markAIChangeReverted(id: change.id, at: try timestamp())
    }

    private func currentFingerprint(_ relative: String) -> String {
        guard let data = try? readNoFollow(relative) else { return Self.absentFingerprint }
        return Self.sha256(data)
    }

    private func scanFiles(preservedInvalidAt: [String: Date] = [:]) throws {
        try scanDirectory(relative: "", preservedInvalidAt: preservedInvalidAt)
    }

    private func scanDirectory(relative: String, preservedInvalidAt: [String: Date]) throws {
        let names = try AnchoredFiles.childNames(rootFD: memoryRootHandle.fd, relative: relative)
        for name in names where !Self.shouldIgnoreName(name) {
            let child = relative.isEmpty ? name : "\(relative)/\(name)"
            if StructuredMemoryLane.contains(child) { continue }
            if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: child) { continue }
            if AnchoredFiles.isDirectory(rootFD: memoryRootHandle.fd, relative: child) {
                try scanDirectory(relative: child, preservedInvalidAt: preservedInvalidAt)
                continue
            }
            let data: Data
            do {
                data = try readNoFollow(child)
            } catch {
                continue
            }
            if child.hasSuffix(".jsonl") {
                try indexSession(relative: child, data: data)
            } else if child.hasSuffix(".md") {
                try indexMarkdown(relative: child, data: data, preservedInvalidAt: preservedInvalidAt[child])
            }
        }
    }

    private func indexMarkdown(relative: String, data: Data, preservedInvalidAt: Date? = nil) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw MemoryStoreError.invalidText }
        let parsed = Self.parse(text)
        let created = parsed.created ?? fileDate(relative) ?? now()
        guard MemoryRanking.isUsable(created) else { throw MemoryStoreError.invalidDate }
        let updated = try timestamp()
        let content = parsed.body.isEmpty ? text : parsed.body
        let fromFile = Self.hiddenDate(status: parsed.proposalStatus, invalidAt: parsed.invalidAt, fallback: created)
        try database.upsert(
            MemoryDocument(
                id: relative,
                path: relative,
                kind: Self.kind(for: relative),
                title: parsed.title,
                abstract: "",
                content: content,
                tags: parsed.tags,
                createdAt: created,
                updatedAt: updated,
                invalidAt: fromFile ?? preservedInvalidAt
            )
        )
    }

    private func indexSession(relative: String, data: Data) throws {
        guard Self.isValidSessionName(relative) else { return }
        try database.removeDocuments(path: relative)
        let lines = Self.parseLines(data)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.role == "user",
               index + 1 < lines.count,
               lines[index + 1].role == "assistant",
               lines[index + 1].sessionID == line.sessionID {
                try upsertTurn(relative: relative, user: line, assistant: lines[index + 1])
                index += 2
            } else {
                try upsertSingle(relative: relative, line: line)
                index += 1
            }
        }
    }

    private func upsertTurn(relative: String, user: StoredLine, assistant: StoredLine) throws {
        try database.upsert(
            MemoryDocument(
                id: "\(relative)#\(user.messageID)",
                path: relative,
                kind: .sessionTurn,
                messageID: user.messageID,
                title: "",
                abstract: "",
                content: user.text + "\n" + assistant.text,
                createdAt: user.timestamp,
                updatedAt: assistant.timestamp
            )
        )
    }

    private func upsertSingle(relative: String, line: StoredLine) throws {
        try database.upsert(
            MemoryDocument(
                id: "\(relative)#\(line.messageID)",
                path: relative,
                kind: .sessionTurn,
                messageID: line.messageID,
                title: "",
                abstract: "",
                content: line.text,
                createdAt: line.timestamp,
                updatedAt: line.timestamp
            )
        )
    }

    private func replaceSessionText(path: String, messageID: String, markdown: String) throws {
        let marker = messageID.split(separator: "#").last.map(String.init) ?? messageID
        let url = try fileURL(path)
        let lines = Self.parseLines(try readNoFollow(path))
        var replaced = false
        var output = Data()
        for line in lines {
            var current = line
            if !replaced, current.messageID == marker || messageID.hasSuffix("#\(current.messageID)") {
                current.text = markdown
                replaced = true
            }
            output.append(try lineData(current))
        }
        guard replaced else { throw MemoryStoreError.documentNotFound }
        try atomicWrite(output, to: url)
        try indexSession(relative: path, data: output)
    }

    private func chronologicalTurns() throws -> [ConsolidationTurn] {
        let names: [String]
        do {
            names = try AnchoredFiles.childNames(rootFD: memoryRootHandle.fd, relative: "sessions")
        } catch {
            return []
        }
        var turns: [ConsolidationTurn] = []
        for name in names where name.hasSuffix(".jsonl") {
            let relative = "sessions/\(name)"
            guard Self.isValidSessionName(relative) else { continue }
            if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: relative) { continue }
            let lines: [StoredLine]
            do {
                lines = Self.parseLines(try readNoFollow(relative))
            } catch {
                continue
            }
            let day = String(name.dropLast(".jsonl".count))
            var index = 0
            while index < lines.count {
                let line = lines[index]
                if line.role == "user",
                   index + 1 < lines.count,
                   lines[index + 1].role == "assistant",
                   lines[index + 1].sessionID == line.sessionID {
                    let assistant = lines[index + 1]
                    let turn = ConversationTurn(
                        sessionID: line.sessionID,
                        user: ConversationMessage(id: line.messageID, text: line.text, timestamp: line.timestamp),
                        assistant: ConversationMessage(id: assistant.messageID, text: assistant.text, timestamp: assistant.timestamp)
                    )
                    turns.append(ConsolidationTurn(turn: turn, contentHash: Self.turnHash(turn), day: day))
                    index += 2
                } else {
                    index += 1
                }
            }
        }
        turns.sort { lhs, rhs in
            if lhs.turn.user.timestamp != rhs.turn.user.timestamp {
                return lhs.turn.user.timestamp < rhs.turn.user.timestamp
            }
            return lhs.turn.user.id < rhs.turn.user.id
        }
        return turns
    }

    private static func turnHash(_ turn: ConversationTurn) -> String {
        let text = "\(turn.user.id)\n\(turn.user.text)\n\(turn.assistant.id)\n\(turn.assistant.text)"
        return sha256(Data(text.utf8))
    }

    private static func frontmatterValue(_ key: String, in text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == "---" else { return nil }
        for line in lines.dropFirst() {
            if line == "---" { break }
            let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key else { continue }
            return unquote(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func parseDay(_ day: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withFullDate]
        guard let date = formatter.date(from: day), MemoryRanking.isUsable(date) else { return nil }
        return date
    }

    private func loadTurns(sessionID: String, limit: Int) throws -> [ConversationTurn] {
        let names: [String]
        do {
            names = try AnchoredFiles.childNames(rootFD: memoryRootHandle.fd, relative: "sessions")
        } catch {
            return []
        }
        var turns: [ConversationTurn] = []
        for name in names.sorted(by: >) where name.hasSuffix(".jsonl") {
            if let start = newSessionStart, start.id == sessionID, name < start.day + ".jsonl" { break }
            let relative = "sessions/\(name)"
            guard Self.isValidSessionName(relative) else { continue }
            if AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: relative) { continue }
            let lines: [StoredLine]
            do {
                lines = Self.parseLines(try readNoFollow(relative))
            } catch {
                continue
            }
            var index = 0
            while index < lines.count {
                let line = lines[index]
                if line.role == "user",
                   index + 1 < lines.count,
                   lines[index + 1].role == "assistant",
                   lines[index + 1].sessionID == line.sessionID {
                    let assistant = lines[index + 1]
                    if line.sessionID == sessionID {
                        turns.append(ConversationTurn(
                            sessionID: line.sessionID,
                            user: ConversationMessage(id: line.messageID, text: line.text, timestamp: line.timestamp),
                            assistant: ConversationMessage(id: assistant.messageID, text: assistant.text, timestamp: assistant.timestamp)
                        ))
                    }
                    index += 2
                } else {
                    index += 1
                }
            }
            if turns.count >= limit { break }
        }
        return turns
    }

    private func atomicWrite(_ data: Data, to url: URL) throws {
        guard let relative = relativePath(of: url.standardizedFileURL) else {
            try data.write(to: url, options: .atomic)
            return
        }
        guard !AnchoredFiles.isSymlink(rootFD: memoryRootHandle.fd, relative: relative) else {
            throw MemoryStoreError.pathEscape
        }
        try AnchoredFiles.replaceFile(rootFD: memoryRootHandle.fd, relative: relative, data: data)
        noteSelfWrite(relative: relative, data: data)
    }

    private func noteSelfWrite(relative: String, data: Data) {
        pruneSelfWrites()
        selfWrites[relative] = WriteFingerprint(hash: Self.sha256(data), until: Date().addingTimeInterval(1.5))
    }

    private func consumeSelfWrite(relative: String, data: Data) -> Bool {
        pruneSelfWrites()
        guard let entry = selfWrites.removeValue(forKey: relative) else { return false }
        return Date() < entry.until && entry.hash == Self.sha256(data)
    }

    private func pruneSelfWrites() {
        let now = Date()
        selfWrites = selfWrites.filter { now < $0.value.until }
    }

    private func readNoFollow(_ relative: String) throws -> Data {
        try AnchoredFiles.read(rootFD: memoryRootHandle.fd, relative: relative)
    }

    private func readText(relative: String) throws -> String {
        let data = try readNoFollow(relative)
        guard let text = String(data: data, encoding: .utf8) else { throw MemoryStoreError.invalidText }
        return text
    }

    private func fileDate(_ relative: String) -> Date? {
        guard let url = try? fileURL(relative),
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              MemoryRanking.isUsable(date) else {
            return nil
        }
        return date
    }

    private func fileURL(_ relative: String) throws -> URL {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(Self.safeComponent) else { throw MemoryStoreError.pathEscape }
        var url = memoryRoot
        for part in parts {
            url.appendPathComponent(part)
            if FileManager.default.fileExists(atPath: url.path) {
                let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values.isSymbolicLink == true {
                    let dest = url.resolvingSymlinksInPath().standardizedFileURL
                    guard isInside(dest) else { throw MemoryStoreError.pathEscape }
                }
            }
        }
        guard isInside(url.standardizedFileURL) else { throw MemoryStoreError.pathEscape }
        return url
    }

    private func isInside(_ url: URL) -> Bool {
        let root = memoryRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }

    private func relativePath(of url: URL) -> String? {
        let root = memoryRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        guard !relative.isEmpty, !relative.contains("..") else { return nil }
        return relative
    }

    private func dayString(_ date: Date) -> String? {
        guard MemoryRanking.isUsable(date) else { return nil }
        var calendar = calendar
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              (1970...2099).contains(year),
              let check = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return nil
        }
        let checkParts = calendar.dateComponents([.year, .month, .day], from: check)
        guard checkParts.year == year, checkParts.month == month, checkParts.day == day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private func persistSession() throws {
        guard let sessionID, let lastActivity, let stamp = Self.formatDate(lastActivity) else { return }
        let startDay = newSessionStart.flatMap { $0.id == sessionID ? $0.day : nil }
        let state = SessionState(sessionID: sessionID, lastActivity: stamp, startDay: startDay)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        try atomicWrite(data, to: runtimeRoot.appendingPathComponent("session-state.json"))
    }

    private func loadSession() throws {
        let url = runtimeRoot.appendingPathComponent("session-state.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data = try Data(contentsOf: url)
        guard let state = try? JSONDecoder().decode(SessionState.self, from: data),
              let date = Self.parseDate(state.lastActivity),
              Self.safeMessageID(state.sessionID) else {
            return
        }
        sessionID = state.sessionID
        lastActivity = date
        if let day = state.startDay, Self.isValidSessionName("sessions/\(day).jsonl") {
            newSessionStart = (state.sessionID, day)
        }
    }

    private func lineData(_ message: ConversationMessage, role: String, sessionID: String) throws -> Data {
        guard let stamp = Self.formatDate(message.timestamp) else { throw MemoryStoreError.invalidDate }
        return try lineData(
            StoredLine(messageID: message.id, sessionID: sessionID, role: role, text: message.text, timestamp: message.timestamp, timestampText: stamp)
        )
    }

    private func lineData(_ line: StoredLine) throws -> Data {
        let record = SessionLine(
            messageID: line.messageID,
            sessionID: line.sessionID,
            role: line.role,
            text: line.text,
            timestamp: line.timestampText
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(record)
        data.append(0x0A)
        return data
    }

    private func storedLine(_ message: ConversationMessage, role: String, sessionID: String) throws -> StoredLine {
        guard let stamp = Self.formatDate(message.timestamp) else { throw MemoryStoreError.invalidDate }
        return StoredLine(
            messageID: message.id,
            sessionID: sessionID,
            role: role,
            text: message.text,
            timestamp: message.timestamp,
            timestampText: stamp
        )
    }

    private func frontmatter(
        id: String,
        title: String,
        tags: [String],
        created: Date,
        extra: [(String, String)]
    ) -> String {
        let stamp = Self.formatDate(created) ?? ""
        var lines = ["---", "id: \(Self.yaml(id))", "title: \(Self.yaml(title))"]
        if tags.isEmpty {
            lines.append("tags: []")
        } else {
            lines.append("tags:")
            lines.append(contentsOf: tags.map { "  - \(Self.yaml($0))" })
        }
        lines.append("created: \(Self.yaml(stamp))")
        lines.append(contentsOf: extra.map { "\($0.0): \(Self.yaml($0.1))" })
        lines.append("---")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func replacingFrontmatter(_ text: String, set: [String: String], remove: [String]) -> String {
        let drop = Set(remove)
        guard text.hasPrefix("---\n") else { return prependedFrontmatter(set) + text }
        let rest = text.dropFirst(4)
        guard let end = rest.range(of: "\n---\n") else { return prependedFrontmatter(set) + text }
        let header = String(rest[..<end.lowerBound])
        let body = String(rest[end.upperBound...])
        var seen = Set<String>()
        var lines: [String] = []
        for raw in header.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            guard let colon = line.firstIndex(of: ":") else {
                lines.append(line)
                continue
            }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            if drop.contains(key) { continue }
            if let value = set[key] {
                lines.append("\(key): \(yaml(value))")
                seen.insert(key)
            } else {
                lines.append(line)
            }
        }
        for key in ["proposal_status", "invalid_at"] {
            guard let value = set[key], !seen.contains(key) else { continue }
            lines.append("\(key): \(yaml(value))")
        }
        return "---\n" + lines.joined(separator: "\n") + "\n---\n" + body
    }

    private static func prependedFrontmatter(_ set: [String: String]) -> String {
        var lines = ["---"]
        for key in ["proposal_status", "invalid_at"] {
            if let value = set[key] {
                lines.append("\(key): \(yaml(value))")
            }
        }
        lines.append("---")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func hiddenDate(status: String?, invalidAt: Date?, fallback: Date) -> Date? {
        if status == "pending" || status == "rejected" {
            return invalidAt ?? fallback
        }
        return invalidAt
    }

    private func slug(_ title: String) -> String {
        var output = ""
        for scalar in title.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar.properties.isIdeographic {
                output.unicodeScalars.append(scalar)
            } else if output.last != "-" {
                output.append("-")
            }
        }
        output = output.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if output.isEmpty { output = "note" }
        if output.count > 24 { output = String(output.prefix(24)) }
        return output
    }

    private static let absentFingerprint = "absent"

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func pinnedRange(_ data: Data) throws -> Range<Data.Index> {
        let starts = ranges(of: Data(pinnedStart.utf8), in: data)
        let ends = ranges(of: Data(pinnedEnd.utf8), in: data)
        guard starts.count == 1, ends.count == 1, starts[0].lowerBound < ends[0].lowerBound else {
            throw MemoryStoreError.pinnedBlockInvalid
        }
        return starts[0].lowerBound..<ends[0].upperBound
    }

    private static func summaryRange(_ data: Data) throws -> Range<Data.Index> {
        let pinned = try pinnedRange(data)
        let starts = ranges(of: Data(summaryStart.utf8), in: data)
        let ends = ranges(of: Data(summaryEnd.utf8), in: data)
        guard starts.count == 1, ends.count == 1,
              starts[0].lowerBound >= pinned.upperBound,
              starts[0].upperBound <= ends[0].lowerBound else {
            throw MemoryStoreError.pinnedBlockInvalid
        }
        return starts[0].lowerBound..<ends[0].upperBound
    }

    private static func summaryRegion(_ data: Data) throws -> Data {
        Data(data[try summaryRange(data)])
    }

    private static func summaryInnerText(_ data: Data) throws -> String {
        let range = try summaryRange(data)
        let start = Data(summaryStart.utf8).count
        let end = Data(summaryEnd.utf8).count
        guard range.count >= start + end else { throw MemoryStoreError.pinnedBlockInvalid }
        var inner = Data(data[range].dropFirst(start).dropLast(end))
        if inner.first == 0x0A { inner.removeFirst() }
        if inner.last == 0x0A { inner.removeLast() }
        guard let text = String(data: inner, encoding: .utf8) else { throw MemoryStoreError.invalidText }
        return text
    }

    private static func skeleton(_ data: Data) throws -> Data {
        let pinned = try pinnedRange(data)
        let summary = try summaryRange(data)
        let pieces = [(pinned, Data("PIN".utf8)), (summary, Data("SUM".utf8))]
            .sorted { $0.0.lowerBound < $1.0.lowerBound }
        var result = Data()
        var cursor = data.startIndex
        for (range, token) in pieces {
            guard range.lowerBound >= cursor else { throw MemoryStoreError.pinnedBlockInvalid }
            result.append(data[cursor..<range.lowerBound])
            result.append(token)
            cursor = range.upperBound
        }
        result.append(data[cursor...])
        return result
    }

    private static func pinnedSkeleton(_ data: Data) throws -> Data {
        let pinned = try pinnedRange(data)
        var result = Data(data[..<pinned.lowerBound])
        result.append(Data("PIN".utf8))
        result.append(data[pinned.upperBound...])
        return result
    }

    /// 首次生成摘要时多出来的那一块，连同前面补上的换行一起拿掉。
    private static func removeFirstSummary(_ current: Data) throws -> Data {
        let summary = try summaryRange(current)
        var cut = summary.lowerBound
        if cut > current.startIndex, current[current.index(before: cut)] == 0x0A {
            cut = current.index(before: cut)
        }
        var result = Data(current[..<cut])
        result.append(current[summary.upperBound...])
        return result
    }

    private static func spliceSummary(_ original: Data, summary: String) throws -> Data {
        let starts = ranges(of: Data(pinnedStart.utf8), in: original)
        let ends = ranges(of: Data(pinnedEnd.utf8), in: original)
        guard starts.count == 1, ends.count == 1, starts[0].lowerBound < ends[0].lowerBound else {
            throw MemoryStoreError.pinnedBlockInvalid
        }
        let pinned = starts[0].lowerBound..<ends[0].upperBound
        let pinnedBytes = Data(original[pinned])
        let summaryStarts = ranges(of: Data(summaryStart.utf8), in: original)
        let summaryEnds = ranges(of: Data(summaryEnd.utf8), in: original)
        var result = Data()
        if summaryStarts.count == 1,
           summaryEnds.count == 1,
           summaryStarts[0].lowerBound >= pinned.upperBound,
           summaryStarts[0].upperBound <= summaryEnds[0].lowerBound {
            result.append(original[..<summaryStarts[0].lowerBound])
            result.append(summaryBlock(summary))
            result.append(original[summaryEnds[0].upperBound...])
        } else if summaryStarts.isEmpty && summaryEnds.isEmpty {
            result.append(original)
            result.append(Data("\n".utf8))
            result.append(summaryBlock(summary))
        } else {
            throw MemoryStoreError.pinnedBlockInvalid
        }
        guard result.count >= pinned.upperBound, Data(result[pinned]) == pinnedBytes else {
            throw MemoryStoreError.pinnedBlockInvalid
        }
        return result
    }

    private static func summaryBlock(_ summary: String) -> Data {
        var data = Data(summaryStart.utf8)
        data.append(Data("\n".utf8))
        data.append(Data(summary.utf8))
        data.append(Data("\n".utf8))
        data.append(Data(summaryEnd.utf8))
        return data
    }

    private static func ranges(of needle: Data, in data: Data) -> [Range<Data.Index>] {
        var found: [Range<Data.Index>] = []
        var search = data.startIndex..<data.endIndex
        while let range = data.range(of: needle, in: search) {
            found.append(range)
            if range.upperBound >= data.endIndex { break }
            search = range.upperBound..<data.endIndex
        }
        return found
    }

    private static func nodeIsSymlink(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFLNK
    }

    private static func directoriesAreIsolated(_ memory: URL, _ runtime: URL) -> Bool {
        let left = memory.standardizedFileURL.path
        let right = runtime.standardizedFileURL.path
        if left == right { return false }
        if right.hasPrefix(left + "/") || left.hasPrefix(right + "/") { return false }
        return true
    }

    /// 文件被删掉后，系统事件仍可能带 `/private` 前缀，而存在时标准化会回到创建时的路径。先标准化还在的父目录，再拼回文件名。
    private static func existingParentForm(of url: URL) -> URL {
        let standardized = url.standardizedFileURL
        let parent = standardized.deletingLastPathComponent()
        guard parent.path != standardized.path, FileManager.default.fileExists(atPath: parent.path) else {
            return standardized
        }
        return parent.standardizedFileURL.appendingPathComponent(standardized.lastPathComponent)
    }

    private static func shouldIgnore(_ url: URL) -> Bool {
        shouldIgnoreName(url.lastPathComponent)
    }

    private static func shouldIgnoreName(_ name: String) -> Bool {
        if name.hasPrefix(".") { return true }
        if name.contains(".sb-") { return true }
        if name.hasSuffix("~") || name.hasSuffix(".tmp") || name.hasSuffix(".swp") || name.hasSuffix(".part") {
            return true
        }
        return false
    }

    private static func safeComponent(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && !part.contains("\0") && !part.contains("\\")
    }

    private static func safeMessageID(_ id: String) -> Bool {
        !id.isEmpty && id.count < 200 && !id.contains("/") && !id.contains("#") && !id.contains("\n") && !id.contains("\0")
    }

    private static func isValidSessionName(_ relative: String) -> Bool {
        guard relative.hasPrefix("sessions/"), relative.hasSuffix(".jsonl") else { return false }
        let day = relative.dropFirst("sessions/".count).dropLast(".jsonl".count)
        guard day.count == 10 else { return false }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: String(day)) else { return false }
        return MemoryRanking.isUsable(date) && formatter.string(from: date) == String(day)
    }

    private static func kind(for relative: String) -> MemoryKind {
        if relative.hasPrefix("notes/") { return .note }
        if relative.hasPrefix("journal/") { return .journal }
        if relative.hasPrefix("sessions/") { return .sessionTurn }
        return .memory
    }

    private static func formatDate(_ date: Date) -> String? {
        guard MemoryRanking.isUsable(date) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text), MemoryRanking.isUsable(date) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text), MemoryRanking.isUsable(date) { return date }
        return nil
    }

    private static func yaml(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func unquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else { return trimmed }
        let inner = trimmed.dropFirst().dropLast()
        return inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func parse(_ text: String) -> ParsedNote {
        guard text.hasPrefix("---\n"), let end = text.dropFirst(4).range(of: "\n---\n") else {
            return ParsedNote(title: "", tags: [], body: text, created: nil)
        }
        let header = String(text.dropFirst(4)[..<end.lowerBound])
        let bodyStart = text.index(end.upperBound, offsetBy: 0)
        // end is in the dropped substring; recompute on the original.
        let headerAndOpen = "---\n" + header + "\n---\n"
        let body = String(text.dropFirst(headerAndOpen.count))
        _ = bodyStart
        var title = ""
        var tags: [String] = []
        var created: Date?
        var proposalStatus: String?
        var invalidAt: Date?
        var collectingTags = false
        for rawLine in header.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if collectingTags {
                if line.hasPrefix("  - ") {
                    tags.append(unquote(String(line.dropFirst(4))))
                    continue
                }
                collectingTags = false
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if key == "tags", value.isEmpty {
                collectingTags = true
                continue
            }
            switch key {
            case "title":
                title = unquote(value)
            case "created":
                created = parseDate(unquote(value))
            case "proposal_status":
                proposalStatus = unquote(value)
            case "invalid_at":
                invalidAt = parseDate(unquote(value))
            default:
                break
            }
        }
        return ParsedNote(title: title, tags: tags, body: body, created: created, proposalStatus: proposalStatus, invalidAt: invalidAt)
    }

    private static func parseLines(_ data: Data) -> [StoredLine] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var lines: [StoredLine] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = String(raw).data(using: .utf8),
                  let record = try? JSONDecoder().decode(SessionLine.self, from: data),
                  safeMessageID(record.messageID),
                  safeMessageID(record.sessionID),
                  let date = parseDate(record.timestamp) else {
                continue
            }
            lines.append(
                StoredLine(
                    messageID: record.messageID,
                    sessionID: record.sessionID,
                    role: record.role,
                    text: record.text,
                    timestamp: date,
                    timestampText: record.timestamp
                )
            )
        }
        return lines
    }

    private static func rawLines(_ data: Data) -> [Data] {
        var lines: [Data] = []
        var current = Data()
        for byte in data {
            current.append(byte)
            if byte == 0x0A {
                lines.append(current)
                current = Data()
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    private static func rawSessionFields(_ line: Data) -> (messageID: String, sessionID: String, role: String)? {
        var body = line
        while let last = body.last, last == 0x0A || last == 0x0D { body.removeLast() }
        guard let record = try? JSONDecoder().decode(SessionLine.self, from: body),
              safeMessageID(record.messageID),
              safeMessageID(record.sessionID) else {
            return nil
        }
        return (record.messageID, record.sessionID, record.role)
    }

    private static func shortID() -> String {
        String(UUID().uuidString.prefix(8)).lowercased()
    }
}

private struct WriteFingerprint {
    var hash: String
    var until: Date
}

private final class AnchoredRoot {
    let fd: Int32

    init(url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { throw MemoryStoreError.pathEscape }
        self.fd = fd
    }

    deinit {
        Darwin.close(fd)
    }
}

private enum AnchoredFiles {
    static func read(rootFD: Int32, relative: String) throws -> Data {
        let fd = try open(rootFD: rootFD, relative: relative, directory: false)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw MemoryStoreError.pathEscape
        }
        return try handle.readToEnd() ?? Data()
    }

    static func nodeExists(rootFD: Int32, relative: String) -> Bool {
        nodeKind(rootFD: rootFD, relative: relative) != nil
    }

    static func regularExists(rootFD: Int32, relative: String) -> Bool {
        nodeKind(rootFD: rootFD, relative: relative) == S_IFREG
    }

    static func isSymlink(rootFD: Int32, relative: String) -> Bool {
        nodeKind(rootFD: rootFD, relative: relative) == S_IFLNK
    }

    static func isDirectory(rootFD: Int32, relative: String) -> Bool {
        nodeKind(rootFD: rootFD, relative: relative) == S_IFDIR
    }

    static func childNames(rootFD: Int32, relative: String) throws -> [String] {
        let fd: Int32
        if relative.isEmpty {
            fd = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 { throw MemoryStoreError.pathEscape }
        } else {
            fd = try open(rootFD: rootFD, relative: relative, directory: true)
        }
        if lseek(fd, 0, SEEK_SET) < 0 {
            Darwin.close(fd)
            throw MemoryStoreError.pathEscape
        }
        guard let dir = fdopendir(fd) else {
            Darwin.close(fd)
            throw MemoryStoreError.pathEscape
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = entryName(entry)
            if name.isEmpty || name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        var name = entry.pointee.d_name
        let size = MemoryLayout.size(ofValue: name)
        return withUnsafePointer(to: &name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: size) {
                String(cString: $0)
            }
        }
    }

    private static func nodeKind(rootFD: Int32, relative: String) -> mode_t? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(safe) else { return nil }
        var fd = Darwin.dup(rootFD)
        if fd < 0 { return nil }
        for (index, part) in parts.enumerated() {
            var info = stat()
            let found = part.withCString { fstatat(fd, $0, &info, AT_SYMLINK_NOFOLLOW) }
            if found != 0 {
                Darwin.close(fd)
                return nil
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK || index == parts.count - 1 {
                Darwin.close(fd)
                return kind
            }
            let next = part.withCString { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            if next < 0 {
                Darwin.close(fd)
                return nil
            }
            Darwin.close(fd)
            fd = next
        }
        Darwin.close(fd)
        return nil
    }

    private static func open(rootFD: Int32, relative: String, directory: Bool) throws -> Int32 {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(safe) else { throw MemoryStoreError.pathEscape }
        var fd = Darwin.dup(rootFD)
        if fd < 0 { throw MemoryStoreError.pathEscape }
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            var flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            if !last || directory { flags |= O_DIRECTORY }
            let next = part.withCString { openat(fd, $0, flags) }
            if next < 0 {
                Darwin.close(fd)
                throw MemoryStoreError.pathEscape
            }
            Darwin.close(fd)
            fd = next
        }
        return fd
    }

    static func clearDirectory(rootFD: Int32) throws {
        for name in try childNames(rootFD: rootFD, relative: "") {
            if isDirectory(rootFD: rootFD, relative: name) {
                let child = try open(rootFD: rootFD, relative: name, directory: true)
                do {
                    defer { Darwin.close(child) }
                    try clearDirectory(rootFD: child)
                }
                guard unlinkat(rootFD, name, AT_REMOVEDIR) == 0 || errno == ENOENT else {
                    throw MemoryStoreError.pathEscape
                }
            } else if unlinkat(rootFD, name, 0) != 0, errno != ENOENT {
                throw MemoryStoreError.pathEscape
            }
        }
    }

    static func createDirectory(rootFD: Int32, relative: String) throws {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(safe) else { throw MemoryStoreError.pathEscape }
        var parent = Darwin.dup(rootFD)
        guard parent >= 0 else { throw MemoryStoreError.pathEscape }
        defer { Darwin.close(parent) }
        for part in parts {
            try ensureDirectory(parent, part)
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw MemoryStoreError.pathEscape }
            Darwin.close(parent)
            parent = next
        }
    }

    static func replaceFile(rootFD: Int32, relative: String, data: Data) throws {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(safe) else { throw MemoryStoreError.pathEscape }
        let duplicated = Darwin.dup(rootFD)
        if duplicated < 0 { throw MemoryStoreError.pathEscape }
        var parent = duplicated
        var opened = [duplicated]
        defer { opened.forEach { Darwin.close($0) } }
        for part in parts.dropLast() {
            try ensureDirectory(parent, part)
            let next = part.withCString { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            if next < 0 { throw MemoryStoreError.pathEscape }
            opened.append(next)
            parent = next
        }
        let name = parts[parts.count - 1]
        let tempName = ".\(UUID().uuidString).tmp"
        let tempFD = tempName.withCString { openat(parent, $0, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644)) }
        if tempFD < 0 { throw MemoryStoreError.pathEscape }
        let wrote = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let count = Darwin.write(tempFD, base.advanced(by: sent), raw.count - sent)
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
        _ = Darwin.close(tempFD)
        if !wrote {
            _ = tempName.withCString { unlinkat(parent, $0, 0) }
            throw MemoryStoreError.pathEscape
        }
        let renamed = tempName.withCString { temp in
            name.withCString { dest in
                renameat(parent, temp, parent, dest)
            }
        }
        if renamed != 0 {
            _ = tempName.withCString { unlinkat(parent, $0, 0) }
            throw MemoryStoreError.pathEscape
        }
    }

    private static func ensureDirectory(_ parent: Int32, _ name: String) throws {
        let created = name.withCString { mkdirat(parent, $0, mode_t(0o755)) }
        if created != 0 && errno != EEXIST { throw MemoryStoreError.pathEscape }
        var info = stat()
        let found = name.withCString { fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }
        if found != 0 || (info.st_mode & S_IFMT) != S_IFDIR { throw MemoryStoreError.pathEscape }
    }

    private static func safe(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && !part.contains("\0") && !part.contains("\\")
    }
}

private struct ParsedNote {
    var title: String
    var tags: [String]
    var body: String
    var created: Date?
    var proposalStatus: String? = nil
    var invalidAt: Date? = nil
}

private struct StoredLine {
    var messageID: String
    var sessionID: String
    var role: String
    var text: String
    var timestamp: Date
    var timestampText: String
}

private struct SessionLine: Codable {
    var messageID: String
    var sessionID: String
    var role: String
    var text: String
    var timestamp: String

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case sessionID = "session_id"
        case role
        case text
        case timestamp
    }
}

private struct SessionState: Codable {
    var sessionID: String
    var lastActivity: String
    var startDay: String?
}
