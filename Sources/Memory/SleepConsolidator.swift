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
        guard let host = parts.host?.lowercased(), host == "localhost" || host == "127.0.0.1" || host == "::1" else {
            return false
        }
        if let port = parts.port, !(1...65535).contains(port) { return false }
        return true
    }

    final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, LoopbackOllama.accepts(url) else { return nil }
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
    private let gate = NSLock()
    private var running = false
    var onBeforeMutation: (@Sendable () async -> Void)?

    init(
        store: MarkdownMemoryStore,
        client: any LLMClientProtocol,
        endpoint: URL,
        policy: SleepConsolidationPolicy = .standard,
        conditions: any SystemConsolidationConditionProvider = SystemPowerAndIdleCondition(),
        localTransport: LLMTransport? = nil
    ) {
        self.store = store
        self.client = client
        self.endpoint = endpoint
        self.policy = policy
        self.conditions = conditions
        self.localTransport = localTransport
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
    func runAutomatically() async throws -> SleepConsolidationResult {
        guard policy.isEnabled else { return .disabled }
        guard await conditions.allowsAutomaticRun(idleThreshold: policy.idleThreshold) else {
            return .skippedNotIdleOrUnplugged
        }
        return try await run(manual: false)
    }

    /// 用户或测试手动触发，不看空闲和电源。
    func runNow() async throws -> SleepConsolidationResult {
        guard policy.isEnabled else { return .disabled }
        return try await run(manual: true)
    }

    func startAutomaticRun() {
        Task { try? await runAutomatically() }
    }

    private func run(manual: Bool) async throws -> SleepConsolidationResult {
        guard begin() else { return .busy }
        defer { finish() }
        _ = manual
        let active: any LLMClientProtocol
        if policy.localOllamaOnly {
            guard LoopbackOllama.accepts(endpoint) else { return .rejectedRemoteEndpoint }
            let configuration = LLMClientConfiguration(
                baseURL: endpoint,
                model: "local",
                apiKey: nil,
                requiresAPIKey: false
            )
            active = LLMClient(configuration: configuration, transport: LoopbackOllama.transport(overriding: localTransport))
        } else {
            active = client
        }
        let turns = try await store.turnsPendingConsolidation()
        guard !turns.isEmpty else { return .nothingToConsolidate }
        let plan: ConsolidationPlan
        do {
            let raw = try await Self.collectText(active.stream(Self.request(turns: turns, cards: try await store.consolidationCardCatalog())))
            guard let parsed = ConsolidationPlan.parse(raw) else { throw SleepConsolidationError.malformedPlan }
            plan = parsed
        } catch is CancellationError {
            throw CancellationError()
        } catch is SleepConsolidationError {
            throw SleepConsolidationError.malformedPlan
        } catch {
            throw SleepConsolidationError.modelFailed
        }
        try Task.checkCancellation()
        let report = try await apply(plan, turns: turns)
        return .completed(report)
    }

    private func apply(_ plan: ConsolidationPlan, turns: [ConsolidationTurn]) async throws -> SleepConsolidationReport {
        var summarized = false
        if let summary = plan.summary, !summary.isEmpty {
            try await checkpoint()
            try await store.updateCoreMemorySummaryByAI(summary)
            summarized = true
        }
        var cardsWritten = 0
        var proposalsFiled = 0
        for (index, card) in plan.cards.enumerated() {
            if card.documentID == MarkdownMemoryStore.coreDocumentID { continue }
            try await checkpoint()
            if card.confidence >= policy.highConfidenceThreshold {
                _ = try await store.applyHighConfidenceCard(
                    existingDocumentID: card.documentID,
                    category: card.category,
                    title: card.title,
                    body: card.body,
                    stableKey: card.documentID == nil ? Self.stableKey(turns: turns, index: index, card: card) : nil
                )
                cardsWritten += 1
            } else if let target = card.documentID, Self.allowsProposal(target) {
                let key = Self.stableKey(turns: turns, index: index, card: card)
                let replacement = try await store.stageReplacementCard(
                    category: card.category,
                    title: card.title,
                    body: card.body,
                    stableKey: key
                )
                if try await fileProposal(
                    .supersede(targetDocumentID: target, replacementDocumentID: replacement),
                    reason: "把握不够，先等你确认：\(card.title)"
                ) {
                    proposalsFiled += 1
                }
            }
        }
        for proposal in plan.proposals where Self.allowsProposal(proposal.targetDocumentID) {
            try await checkpoint()
            let action: MemoryProposalAction
            switch proposal.op {
            case "delete":
                action = .delete(targetDocumentID: proposal.targetDocumentID)
            case "merge":
                action = .merge(
                    targetDocumentID: proposal.targetDocumentID,
                    replacementDocumentID: proposal.replacementDocumentID ?? proposal.targetDocumentID
                )
            default:
                action = .supersede(
                    targetDocumentID: proposal.targetDocumentID,
                    replacementDocumentID: proposal.replacementDocumentID ?? proposal.targetDocumentID
                )
            }
            if try await fileProposal(action, reason: proposal.reason) {
                proposalsFiled += 1
            }
        }
        var journalWritten = false
        if policy.writeDailyJournal, let journal = plan.journal, !journal.isEmpty, let day = turns.last?.day {
            try await checkpoint()
            _ = try await store.writeConsolidationJournal(day: day, body: journal)
            journalWritten = true
        }
        guard let last = turns.last else {
            return SleepConsolidationReport(summarized: summarized, cardsWritten: cardsWritten, proposalsFiled: proposalsFiled, journalWritten: journalWritten, watermarkMessageID: "")
        }
        try await checkpoint()
        try await store.rememberConsolidatedMessages(turns.map(\.turn.user.id))
        try await store.setDistillationWatermark(MemoryDistillationWatermark(messageID: last.turn.user.id, contentHash: last.contentHash))
        return SleepConsolidationReport(
            summarized: summarized,
            cardsWritten: cardsWritten,
            proposalsFiled: proposalsFiled,
            journalWritten: journalWritten,
            watermarkMessageID: last.turn.user.id
        )
    }

    private func checkpoint() async throws {
        await onBeforeMutation?()
        try Task.checkCancellation()
    }

    private func fileProposal(_ action: MemoryProposalAction, reason: String) async throws -> Bool {
        let pending = try await store.proposals(status: .pending, limit: 100)
        if pending.contains(where: { $0.action == action }) { return false }
        _ = try await store.submitProposal(action: action, reason: reason)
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
        return Proposal(op: op, targetDocumentID: target, replacementDocumentID: replacement, reason: reason)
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
        guard let value, !(value is Bool), let number = value as? NSNumber else { return nil }
        let numberValue = number.doubleValue
        guard numberValue.isFinite else { return nil }
        return numberValue
    }
}
