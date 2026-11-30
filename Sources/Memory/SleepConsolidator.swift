import CoreGraphics
import CryptoKit
import Foundation
import IOKit.ps

struct ConsolidationTurn: Equatable, Sendable {
    var turn: ConversationTurn
    var contentHash: String
    var day: String
}

struct ConsolidationCardRef: Equatable, Sendable {
    var documentID: String
    var title: String
}

struct SleepConsolidationPolicy: Sendable, Equatable {
    var isEnabled: Bool
    var localOllamaOnly: Bool
    var writeDailyJournal: Bool
    var highConfidenceThreshold: Double
    var idleThreshold: TimeInterval
    var localModelName: String

    init(
        isEnabled: Bool,
        localOllamaOnly: Bool,
        writeDailyJournal: Bool,
        highConfidenceThreshold: Double,
        idleThreshold: TimeInterval,
        localModelName: String = LLMProviderPreset.ollama.defaultModel
    ) {
        self.isEnabled = isEnabled
        self.localOllamaOnly = localOllamaOnly
        self.writeDailyJournal = writeDailyJournal
        self.highConfidenceThreshold = highConfidenceThreshold
        self.idleThreshold = idleThreshold
        let trimmed = localModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.localModelName = trimmed.isEmpty ? LLMProviderPreset.ollama.defaultModel : trimmed
    }

    static let standard = SleepConsolidationPolicy(
        isEnabled: false,
        localOllamaOnly: true,
        writeDailyJournal: false,
        highConfidenceThreshold: 0.8,
        idleThreshold: 10 * 60
    )
}

struct SleepConsolidationEstimate: Equatable, Sendable {
    var turnCount: Int
    var firstDay: String?
    var lastDay: String?
    var estimatedTokens: Int
}

struct SleepConsolidationReport: Equatable, Sendable {
    var summarized: Bool
    var cardsWritten: Int
    var proposalsFiled: Int
    var journalWritten: Bool
    var watermarkMessageID: String
    var aboutEntriesWritten = 0
    var partialFailure: String? = nil
}

enum SleepConsolidationResult: Equatable, Sendable {
    case disabled
    case skippedNotIdleOrUnplugged
    case nothingToConsolidate
    case busy
    case rejectedRemoteEndpoint
    case completed(SleepConsolidationReport)
}

enum SleepConsolidationError: Error, Equatable, Sendable {
    case malformedPlan
    case modelFailed
}

protocol SystemConsolidationConditionProvider: Sendable {
    func allowsAutomaticRun(idleThreshold: TimeInterval) async -> Bool
}

/// 默认看系统空闲时长和是否插电。测试可以换成自己的判断。
struct SystemPowerAndIdleCondition: SystemConsolidationConditionProvider {
    func allowsAutomaticRun(idleThreshold: TimeInterval) async -> Bool {
        let mouse = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let key = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let idle = min(mouse, key)
        return idle >= idleThreshold && Self.isPluggedIn()
    }

    private static func isPluggedIn() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        if list.isEmpty { return true }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            let state = description[kIOPSPowerSourceStateKey as String] as? String
            if state == kIOPSACPowerValue as String { return true }
        }
        return false
    }
}

struct FixedConsolidationCondition: SystemConsolidationConditionProvider {
    var ready: Bool
    func allowsAutomaticRun(idleThreshold: TimeInterval) async -> Bool { ready }
}

enum LoopbackOllama {
    static func accepts(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        guard parts.scheme?.lowercased() == "http" else { return false }
        if parts.user != nil || parts.password != nil { return false }
        let rawHost = parts.host ?? parts.percentEncodedHost ?? url.host
        guard let rawHost else { return false }
        let host = normalizeHost(rawHost)
        guard host == "localhost" || host == "127.0.0.1" || host == "::1" else { return false }
        if let port = parts.port, !(1...65535).contains(port) { return false }
        return true
    }

    /// Foundation 对 `http://[::1]:11434` 会给出带方括号的主机名，先剥掉再比较。
    static func normalizeHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix("["), value.hasSuffix("]"), value.count >= 2 {
            value.removeFirst()
            value.removeLast()
        }
        return value
    }

    final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, LoopbackOllama.accepts(url),
                  LLMRedirectGuard.allows(from: task.originalRequest?.url, to: url) else { return nil }
            return request
        }
    }

    static let redirectGuard = RedirectGuard()
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: redirectGuard, delegateQueue: nil)
    }()

    static func transport(overriding inner: LLMTransport? = nil) -> LLMTransport {
        let base = inner ?? LLMTransport.urlSession(session)
        return LLMTransport { request in
            guard let url = request.url, accepts(url) else { throw SleepConsolidationError.modelFailed }
            return try await base.fetch(request)
        }
    }
}

/// 空闲时把新对话整理进记忆。关掉、没插电或不空闲时什么都不发给模型。
final class SleepConsolidator: @unchecked Sendable {
    private let store: MarkdownMemoryStore
    private let client: any LLMClientProtocol
    private let endpoint: URL
    private let policy: SleepConsolidationPolicy
    private let conditions: any SystemConsolidationConditionProvider
    private let localTransport: LLMTransport?
    private let legacyMode: Bool
    private let gate = NSLock()
    private var running = false
    var onBeforeMutation: (@Sendable () async throws -> Void)?

    init(
        store: MarkdownMemoryStore,
        client: any LLMClientProtocol,
        endpoint: URL,
        policy: SleepConsolidationPolicy = .standard,
        conditions: any SystemConsolidationConditionProvider = SystemPowerAndIdleCondition(),
        localTransport: LLMTransport? = nil,
        legacyMode: Bool = false
    ) {
        self.store = store
        self.client = client
        self.endpoint = endpoint
        self.policy = policy
        self.conditions = conditions
        self.localTransport = localTransport
        self.legacyMode = legacyMode
    }

    func estimatePendingBatch() async throws -> SleepConsolidationEstimate {
        let turns = try await store.turnsPendingConsolidation()
        let tokens = turns.reduce(0) { partial, item in
            partial + ApproxTokenCount.estimate(item.turn.user.text) + ApproxTokenCount.estimate(item.turn.assistant.text)
        }
        return SleepConsolidationEstimate(
            turnCount: turns.count,
            firstDay: turns.first?.day,
            lastDay: turns.last?.day,
            estimatedTokens: tokens
        )
    }

    /// 后台自动跑。不空闲或没插电就直接返回，不占用桌宠状态。
    func runAutomatically(
        shouldContinue: (@Sendable () async -> Bool)? = nil
    ) async throws -> SleepConsolidationResult {
        guard policy.isEnabled else { return .disabled }
        guard await conditions.allowsAutomaticRun(idleThreshold: policy.idleThreshold) else {
            return .skippedNotIdleOrUnplugged
        }
        try Task.checkCancellation()
        if let shouldContinue, !(await shouldContinue()) { throw CancellationError() }
        try Task.checkCancellation()
        return try await run(automaticCheck: { [conditions, policy] in
            guard await conditions.allowsAutomaticRun(idleThreshold: policy.idleThreshold) else {
                throw CancellationError()
            }
            if let shouldContinue, !(await shouldContinue()) { throw CancellationError() }
        })
    }

    /// 用户或测试手动触发，不看空闲和电源。
    func runNow() async throws -> SleepConsolidationResult {
        guard policy.isEnabled else { return .disabled }
        return try await run(automaticCheck: nil)
    }

    func startAutomaticRun() {
        Task { try? await runAutomatically() }
    }

    /// 丢掉还没做完的整理计划。下一轮会重新问模型，不会把旧计划写回来。
    func discardPendingPlan() async throws {
        try await store.discardPendingConsolidation()
    }

    private struct ConsolidationJob: Codable, Equatable, Sendable {
        var messageIDs: [String]
        var watermarkMessageID: String
        var watermarkHash: String
        var summarized: Bool
        var cardsWritten: Int
        var proposalsFiled: Int
        var journalWritten: Bool
        var steps: [ConsolidationStep]
    }

    private struct ConsolidationStep: Codable, Equatable, Sendable {
        var id: String
        var kind: String
        var completed: Bool
        var summary: String? = nil
        var documentID: String? = nil
        var category: String? = nil
        var title: String? = nil
        var body: String? = nil
        var stableKey: String? = nil
        var proposalOp: String? = nil
        var targetDocumentID: String? = nil
        var replacementDocumentID: String? = nil
        var reason: String? = nil
        var journalDay: String? = nil
        var journalBody: String? = nil
    }

    private typealias AutomaticCheck = @Sendable () async throws -> Void

    private func run(automaticCheck: AutomaticCheck?) async throws -> SleepConsolidationResult {
        guard begin() else { return .busy }
        defer { finish() }
        let generation = try await store.consolidationClearGeneration()
        if legacyMode, let saved = try await store.pendingConsolidationData() {
            guard let job = try? JSONDecoder().decode(ConsolidationJob.self, from: saved) else {
                throw SleepConsolidationError.malformedPlan
            }
            return .completed(try await resume(job, generation: generation, automaticCheck: automaticCheck))
        }
        let active: any LLMClientProtocol
        if policy.localOllamaOnly {
            guard LoopbackOllama.accepts(endpoint) else { return .rejectedRemoteEndpoint }
            let configuration = LLMClientConfiguration(
                baseURL: endpoint,
                model: policy.localModelName,
                apiKey: nil,
                requiresAPIKey: false
            )
            active = LLMClient(configuration: configuration, transport: LoopbackOllama.transport(overriding: localTransport))
        } else {
            active = client
        }
        let turns = try await store.turnsPendingConsolidation()
        guard !turns.isEmpty else { return .nothingToConsolidate }
        if !legacyMode {
            return try await runLightweight(turns: turns, active: active, generation: generation, automaticCheck: automaticCheck)
        }
        let job: ConsolidationJob
        do {
            let raw = try await Self.collectText(active.stream(Self.request(turns: turns, cards: try await store.consolidationCardCatalog())))
            guard let parsed = ConsolidationPlan.parse(raw) else { throw SleepConsolidationError.malformedPlan }
            job = try await makeJob(plan: parsed, turns: turns)
        } catch is CancellationError {
            throw CancellationError()
        } catch is SleepConsolidationError {
            throw SleepConsolidationError.malformedPlan
        } catch {
            throw SleepConsolidationError.modelFailed
        }
        let data = try JSONEncoder().encode(job)
        try await checkBeforeWrite(automaticCheck)
        try await store.savePendingConsolidation(data, expectedClearGeneration: generation)
        return .completed(try await resume(job, generation: generation, automaticCheck: automaticCheck))
    }

    @discardableResult
    func undoLastConsolidation() async throws -> Bool {
        try await store.undoLastConsolidation()
    }

    private func runLightweight(
        turns: [ConsolidationTurn], active: any LLMClientProtocol, generation: Int, automaticCheck: AutomaticCheck?
    ) async throws -> SleepConsolidationResult {
        let baseline = try await store.listAboutMe()
        let batch = Array(turns.prefix(80))
        guard let last = batch.last else { return .nothingToConsolidate }
        let instructions = """
        你负责更新桌宠的「关于我」。只依据用户自己的明确表达，整理性格、喜好、近况和回答风格。
        过滤一次性知识问答、待办、账号密钥，也不要把桌宠说的话当作用户事实。
        只返回 JSON：{"upserts":[{"id":"已有条目 ID；新条目省略","text":"简短事实","category":"personality|preference|status|style"}],"removeIDs":["已过时的近况 ID 或确认重复条目的 ID"]}。
        合并重复时优先更新已有 ID；没有可靠依据就保留原条目。无变化时两个数组传空。
        """
        let about = baseline.prefix(300).map { "[\($0.id)] \($0.category.rawValue)：\($0.text.prefix(800))" }
        let transcript = batch.map { "[\($0.day)] 用户：\($0.turn.user.text.prefix(1500))" }
        let input = "已有条目：\n" + about.joined(separator: "\n") + "\n增量对话：\n" + transcript.joined(separator: "\n")
        let raw: String
        do {
            raw = try await Self.collectText(active.stream(LLMRequest(messages: [.system(instructions), .user(input)], tools: [])))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SleepConsolidationError.modelFailed
        }
        let entries = try Self.mergeAbout(raw, baseline: baseline, at: last.turn.user.timestamp)
        try await checkpoint(automaticCheck)
        let written = try await store.applyAboutConsolidation(entries, baseline: baseline, expectedClearGeneration: generation)
        let watermark = MemoryDistillationWatermark(messageID: last.turn.user.id, contentHash: last.contentHash)
        var report = SleepConsolidationReport(
            summarized: written > 0, cardsWritten: written, proposalsFiled: 0, journalWritten: false,
            watermarkMessageID: last.turn.user.id, aboutEntriesWritten: written
        )
        do {
            try await checkpoint(automaticCheck)
            try await store.finishConsolidation(processedIDs: batch.map { $0.turn.user.id },
                                                watermark: watermark, expectedClearGeneration: generation)
        } catch MemoryStoreError.consolidationCleared {
            throw MemoryStoreError.consolidationCleared
        } catch is CancellationError where automaticCheck != nil {
            throw CancellationError()
        } catch {
            guard written > 0 else { throw error }
            report.partialFailure = "已更新「关于我」，整理进度尚未保存。"
        }
        return .completed(report)
    }

    private struct AboutPlan: Decodable {
        struct Upsert: Decodable {
            let id: String?
            let text: String
            let category: AboutMeEntry.Category
        }

        let upserts: [Upsert]
        let removeIDs: [String]
    }

    private static func mergeAbout(_ raw: String, baseline: [AboutMeEntry], at date: Date) throws -> [AboutMeEntry] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```"), let firstLine = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstLine)...].dropLast(3))
        }
        guard let plan = try? JSONDecoder().decode(AboutPlan.self, from: Data(text.utf8)),
              plan.upserts.count <= 100, plan.removeIDs.count <= 300 else {
            throw SleepConsolidationError.malformedPlan
        }
        var entries = baseline
        let removals = Set(plan.removeIDs)
        var updatedIDs = Set<String>()
        for update in plan.upserts {
            let clean = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.utf8.count <= 4000 else { throw SleepConsolidationError.malformedPlan }
            if let id = update.id {
                guard updatedIDs.insert(id).inserted, !removals.contains(id),
                      let index = entries.firstIndex(where: { $0.id == id }) else {
                    throw SleepConsolidationError.malformedPlan
                }
                if entries[index].text != clean || entries[index].category != update.category {
                    entries[index] = AboutMeEntry(id: id, text: clean, category: update.category, updatedAt: date)
                }
            } else {
                entries.append(AboutMeEntry(text: clean, category: update.category, updatedAt: date))
            }
        }
        // Only stale statuses or duplicates may be removed. Other facts can be updated in place.
        entries.removeAll { entry in
            removals.contains(entry.id) && entry.category == .status
        }
        var seen: [AboutMeEntry.Category: Set<String>] = [:]
        return entries.filter { entry in
            let key = entry.text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return seen[entry.category, default: []].insert(key).inserted
        }
    }

    private func resume(
        _ initial: ConsolidationJob, generation: Int, automaticCheck: AutomaticCheck?
    ) async throws -> SleepConsolidationReport {
        var job = initial
        for index in job.steps.indices where !job.steps[index].completed {
            try await checkpoint(automaticCheck)
            try await perform(job.steps[index], generation: generation, automaticCheck: automaticCheck)
            // Save the receipt for the step we just wrote before checking whether another
            // write may start. The store still rejects progress from a cleared generation.
            job.steps[index].completed = true
            let data = try JSONEncoder().encode(job)
            try await store.savePendingConsolidation(data, expectedClearGeneration: generation)
        }
        try await checkpoint(automaticCheck)
        try await store.finishConsolidation(
            processedIDs: job.messageIDs,
            watermark: MemoryDistillationWatermark(messageID: job.watermarkMessageID, contentHash: job.watermarkHash),
            expectedClearGeneration: generation
        )
        return SleepConsolidationReport(
            summarized: job.summarized,
            cardsWritten: job.cardsWritten,
            proposalsFiled: job.proposalsFiled,
            journalWritten: job.journalWritten,
            watermarkMessageID: job.watermarkMessageID
        )
    }

    private func makeJob(plan: ConsolidationPlan, turns: [ConsolidationTurn]) async throws -> ConsolidationJob {
        guard let last = turns.last else { throw SleepConsolidationError.malformedPlan }
        var steps: [ConsolidationStep] = []
        var summarized = false
        var cardsWritten = 0
        var proposalsFiled = 0
        var journalWritten = false
        if let summary = plan.summary, !summary.isEmpty {
            steps.append(ConsolidationStep(id: "summary", kind: "summary", completed: false, summary: summary))
            summarized = true
        }
        for (index, card) in plan.cards.enumerated() {
            if card.documentID == MarkdownMemoryStore.coreDocumentID { continue }
            if card.confidence >= policy.highConfidenceThreshold {
                let creating = card.documentID == nil
                if let existing = card.documentID {
                    let updatable = try await store.isActiveOrdinaryMemoryCard(existing)
                    if !updatable { throw SleepConsolidationError.malformedPlan }
                }
                steps.append(
                    ConsolidationStep(
                        id: "card-\(index)",
                        kind: creating ? "create" : "update",
                        completed: false,
                        documentID: card.documentID,
                        category: card.category,
                        title: card.title,
                        body: card.body,
                        stableKey: creating ? Self.stableKey(turns: turns, index: index, card: card) : nil
                    )
                )
                cardsWritten += 1
            } else if let target = card.documentID, Self.allowsProposal(target) {
                try await requireExistingTarget(target)
                steps.append(
                    ConsolidationStep(
                        id: "stage-\(index)",
                        kind: "stage",
                        completed: false,
                        category: card.category,
                        title: card.title,
                        body: card.body,
                        stableKey: Self.stableKey(turns: turns, index: index, card: card),
                        targetDocumentID: target,
                        reason: "把握不够，先等你确认：\(card.title)"
                    )
                )
                proposalsFiled += 1
            }
        }
        for (index, proposal) in plan.proposals.enumerated() where Self.allowsProposal(proposal.targetDocumentID) {
            if proposal.op == "delete" {
                try await requireExistingTarget(proposal.targetDocumentID)
                steps.append(
                    ConsolidationStep(
                        id: "proposal-\(index)",
                        kind: "proposal",
                        completed: false,
                        proposalOp: proposal.op,
                        targetDocumentID: proposal.targetDocumentID,
                        reason: proposal.reason
                    )
                )
            } else if proposal.op == "merge" || proposal.op == "supersede" {
                try await requireExistingTarget(proposal.targetDocumentID)
                if let body = proposal.body, !body.isEmpty {
                    let category = proposal.category ?? "thoughts"
                    guard ["preferences", "plans", "thoughts", "life"].contains(category) else {
                        throw SleepConsolidationError.malformedPlan
                    }
                    steps.append(
                        ConsolidationStep(
                            id: "proposal-\(index)",
                            kind: "stage",
                            completed: false,
                            category: category,
                            title: proposal.title ?? "候选",
                            body: body,
                            stableKey: Self.proposalKey(turns: turns, index: index, op: proposal.op, target: proposal.targetDocumentID, body: body),
                            proposalOp: proposal.op,
                            targetDocumentID: proposal.targetDocumentID,
                            reason: proposal.reason
                        )
                    )
                } else if let candidate = proposal.replacementDocumentID,
                          try await store.consolidationTargetState(candidate) == .pendingCandidate {
                    steps.append(
                        ConsolidationStep(
                            id: "proposal-\(index)",
                            kind: "proposal",
                            completed: false,
                            proposalOp: proposal.op,
                            targetDocumentID: proposal.targetDocumentID,
                            replacementDocumentID: candidate,
                            reason: proposal.reason
                        )
                    )
                } else {
                    throw SleepConsolidationError.malformedPlan
                }
            } else {
                throw SleepConsolidationError.malformedPlan
            }
            proposalsFiled += 1
        }
        if policy.writeDailyJournal, let journal = plan.journal, !journal.isEmpty {
            steps.append(
                ConsolidationStep(
                    id: "journal",
                    kind: "journal",
                    completed: false,
                    journalDay: last.day,
                    journalBody: journal
                )
            )
            journalWritten = true
        }
        return ConsolidationJob(
            messageIDs: turns.map(\.turn.user.id),
            watermarkMessageID: last.turn.user.id,
            watermarkHash: last.contentHash,
            summarized: summarized,
            cardsWritten: cardsWritten,
            proposalsFiled: proposalsFiled,
            journalWritten: journalWritten,
            steps: steps
        )
    }

    private func perform(_ step: ConsolidationStep, generation: Int, automaticCheck: AutomaticCheck?) async throws {
        switch step.kind {
        case "summary":
            guard let summary = step.summary else { throw SleepConsolidationError.malformedPlan }
            try await store.updateCoreMemorySummaryByAI(summary, expectedClearGeneration: generation)
        case "create", "update":
            guard let category = step.category, let title = step.title, let body = step.body else {
                throw SleepConsolidationError.malformedPlan
            }
            _ = try await store.applyHighConfidenceCard(
                existingDocumentID: step.kind == "update" ? step.documentID : nil,
                category: category,
                title: title,
                body: body,
                stableKey: step.kind == "create" ? step.stableKey : nil,
                expectedClearGeneration: generation
            )
        case "stage":
            guard let category = step.category,
                  let title = step.title,
                  let body = step.body,
                  let key = step.stableKey,
                  let target = step.targetDocumentID else {
                throw SleepConsolidationError.malformedPlan
            }
            let replacement = try await store.stageReplacementCard(
                category: category,
                title: title,
                body: body,
                stableKey: key,
                expectedClearGeneration: generation
            )
            let action: MemoryProposalAction
            if step.proposalOp == "merge" {
                action = .merge(targetDocumentID: target, replacementDocumentID: replacement)
            } else {
                action = .supersede(targetDocumentID: target, replacementDocumentID: replacement)
            }
            _ = try await fileProposal(action, reason: step.reason ?? "把握不够，先等你确认", generation: generation, automaticCheck: automaticCheck)
        case "proposal":
            guard let op = step.proposalOp, let target = step.targetDocumentID else {
                throw SleepConsolidationError.malformedPlan
            }
            let action: MemoryProposalAction
            switch op {
            case "delete":
                action = .delete(targetDocumentID: target)
            case "merge":
                guard let replacement = step.replacementDocumentID, !replacement.isEmpty, replacement != target else {
                    throw SleepConsolidationError.malformedPlan
                }
                action = .merge(targetDocumentID: target, replacementDocumentID: replacement)
            case "supersede":
                guard let replacement = step.replacementDocumentID, !replacement.isEmpty, replacement != target else {
                    throw SleepConsolidationError.malformedPlan
                }
                action = .supersede(targetDocumentID: target, replacementDocumentID: replacement)
            default:
                throw SleepConsolidationError.malformedPlan
            }
            _ = try await fileProposal(action, reason: step.reason ?? "睡眠整理建议", generation: generation, automaticCheck: automaticCheck)
        case "journal":
            guard let day = step.journalDay, let body = step.journalBody else {
                throw SleepConsolidationError.malformedPlan
            }
            _ = try await store.writeConsolidationJournal(day: day, body: body, expectedClearGeneration: generation)
        default:
            throw SleepConsolidationError.malformedPlan
        }
    }

    private func checkpoint(_ automaticCheck: AutomaticCheck?) async throws {
        try await onBeforeMutation?()
        try await checkBeforeWrite(automaticCheck)
    }

    private func checkBeforeWrite(_ automaticCheck: AutomaticCheck?) async throws {
        try Task.checkCancellation()
        try await automaticCheck?()
        try Task.checkCancellation()
    }

    private func requireExistingTarget(_ id: String) async throws {
        let state = try await store.consolidationTargetState(id)
        if state == .missing { throw SleepConsolidationError.malformedPlan }
    }

    private func fileProposal(
        _ action: MemoryProposalAction, reason: String, generation: Int, automaticCheck: AutomaticCheck?
    ) async throws -> Bool {
        let pending = try await store.proposals(status: .pending, limit: 100)
        if pending.contains(where: { $0.action == action }) { return false }
        try await checkBeforeWrite(automaticCheck)
        _ = try await store.submitProposal(action: action, reason: reason, expectedClearGeneration: generation)
        return true
    }

    private func begin() -> Bool {
        gate.lock()
        defer { gate.unlock() }
        if running { return false }
        running = true
        return true
    }

    private func finish() {
        gate.lock()
        running = false
        gate.unlock()
    }

    private static func allowsProposal(_ target: String) -> Bool {
        target != MarkdownMemoryStore.coreDocumentID && !target.hasPrefix("\(MarkdownMemoryStore.coreDocumentID)#")
    }

    static func isLoopback(_ url: URL) -> Bool {
        LoopbackOllama.accepts(url)
    }

    private static func proposalKey(turns: [ConsolidationTurn], index: Int, op: String, target: String, body: String) -> String {
        let batch = turns.map { "\($0.turn.user.id):\($0.contentHash)" }.joined(separator: "|")
        let raw = "\(batch)#proposal#\(index)#\(op)#\(target)#\(body)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func stableKey(turns: [ConsolidationTurn], index: Int, card: ConsolidationPlan.Card) -> String {
        let batch = turns.map { "\($0.turn.user.id):\($0.contentHash)" }.joined(separator: "|")
        let raw = "\(batch)#\(index)#\(card.documentID ?? "")#\(card.category)#\(card.title)#\(card.body)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func request(turns: [ConsolidationTurn], cards: [ConsolidationCardRef]) -> LLMRequest {
        var lines = ["请只返回一个 JSON 对象，不要加解释。", "字段：summary, cards, proposals, journal。", "cards 里 confidence 取 0 到 1。", "已有记忆卡："]
        if cards.isEmpty {
            lines.append("（无）")
        } else {
            lines.append(contentsOf: cards.map { "\($0.documentID) \($0.title)" })
        }
        lines.append("待整理对话：")
        for item in turns {
            lines.append("[\(item.day)] 用户(\(item.turn.user.id))：\(item.turn.user.text)")
            lines.append("桌宠：\(item.turn.assistant.text)")
        }
        return LLMRequest(messages: [.system("你是桌宠的记忆整理助手，只输出 JSON。"), .user(lines.joined(separator: "\n"))], tools: [])
    }

    private static func collectText(_ stream: AsyncThrowingStream<LLMOutputChunk, Error>) async throws -> String {
        var text = ""
        for try await chunk in stream {
            if case .text(let piece) = chunk { text += piece }
        }
        return text
    }
}

private struct ConsolidationPlan {
    struct Card {
        var documentID: String?
        var category: String
        var title: String
        var body: String
        var confidence: Double
    }

    struct Proposal {
        var op: String
        var targetDocumentID: String
        var replacementDocumentID: String?
        var reason: String
        var title: String?
        var body: String?
        var category: String?
    }

    var summary: String?
    var cards: [Card]
    var proposals: [Proposal]
    var journal: String?

    static func parse(_ text: String) -> ConsolidationPlan? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            trimmed = lines.dropFirst().joined(separator: "\n")
            if let range = trimmed.range(of: "```", options: .backwards) {
                trimmed = String(trimmed[..<range.lowerBound])
            }
        }
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let summary = optionalString(json["summary"]), let journal = optionalString(json["journal"]) else { return nil }
        var cards: [Card] = []
        if json["cards"] != nil {
            guard let raw = json["cards"] as? [Any] else { return nil }
            for item in raw {
                guard let fields = item as? [String: Any], let card = card(fields) else { return nil }
                cards.append(card)
            }
        }
        var proposals: [Proposal] = []
        if json["proposals"] != nil {
            guard let raw = json["proposals"] as? [Any] else { return nil }
            for item in raw {
                guard let fields = item as? [String: Any], let proposal = proposal(fields) else { return nil }
                proposals.append(proposal)
            }
        }
        return ConsolidationPlan(summary: summary.text, cards: cards, proposals: proposals, journal: journal.text)
    }

    private static func card(_ item: [String: Any]) -> Card? {
        guard let title = item["title"] as? String, let body = item["body"] as? String else { return nil }
        guard let confidence = finiteNumber(item["confidence"]), (0...1).contains(confidence) else { return nil }
        let documentID: String?
        if let raw = item["documentID"], !(raw is NSNull) {
            guard let value = raw as? String else { return nil }
            documentID = value
        } else {
            documentID = nil
        }
        let category: String
        if let raw = item["category"] {
            guard let value = raw as? String, ["preferences", "plans", "thoughts", "life"].contains(value) else { return nil }
            category = value
        } else {
            category = "thoughts"
        }
        return Card(documentID: documentID, category: category, title: title, body: body, confidence: confidence)
    }

    private static func proposal(_ item: [String: Any]) -> Proposal? {
        guard let op = item["op"] as? String, ["delete", "merge", "supersede"].contains(op) else { return nil }
        guard let target = item["targetDocumentID"] as? String, !target.isEmpty else { return nil }
        let replacement: String?
        if let raw = item["replacementDocumentID"], !(raw is NSNull) {
            guard let value = raw as? String else { return nil }
            replacement = value
        } else {
            replacement = nil
        }
        let reason: String
        if let raw = item["reason"], !(raw is NSNull) {
            guard let value = raw as? String else { return nil }
            reason = value
        } else {
            reason = "睡眠整理建议"
        }
        guard let titleField = optionalString(item["title"]),
              let bodyField = optionalString(item["body"]),
              let categoryField = optionalString(item["category"]) else { return nil }
        if let category = categoryField.text, !["preferences", "plans", "thoughts", "life"].contains(category) {
            return nil
        }
        let hasBody = !(bodyField.text ?? "").isEmpty
        if op == "merge" || op == "supersede" {
            let distinct = replacement != nil && !replacement!.isEmpty && replacement != target
            if !hasBody && !distinct { return nil }
        }
        return Proposal(
            op: op,
            targetDocumentID: target,
            replacementDocumentID: replacement,
            reason: reason,
            title: titleField.text,
            body: bodyField.text,
            category: categoryField.text
        )
    }

    private struct OptionalText {
        var text: String?
    }

    private static func optionalString(_ value: Any?) -> OptionalText? {
        if value == nil || value is NSNull { return OptionalText(text: nil) }
        guard let text = value as? String else { return nil }
        return OptionalText(text: text)
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        guard let value else { return nil }
        let object = value as AnyObject
        if CFGetTypeID(object) == CFBooleanGetTypeID() { return nil }
        guard let number = object as? NSNumber else { return nil }
        let numberValue = number.doubleValue
        guard numberValue.isFinite else { return nil }
        return numberValue
    }
}
