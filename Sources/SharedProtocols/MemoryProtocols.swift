import Foundation

enum MemoryKind: String, Codable, Sendable {
    case memory
    case note
    case journal
    case sessionTurn = "session_turn"
}

enum MemorySearchColumn: String, Codable, Hashable, Sendable {
    case naturalLanguage = "tokenized_nl"
    case bigram = "tokenized_bigram"
}

struct MemorySearchHit: Codable, Equatable, Sendable {
    let documentID: String
    let kind: MemoryKind
    let relativePath: String
    let messageID: String?
    let title: String
    let excerpt: String
    let matchedColumns: Set<MemorySearchColumn>
    /// A larger score ranks ahead of a smaller score.
    let score: Double
    let invalidAt: Date?
}

struct ConversationMessage: Codable, Equatable, Sendable {
    let id: String
    let text: String
    let timestamp: Date
}

struct ConversationTurn: Codable, Equatable, Sendable {
    let sessionID: String
    let user: ConversationMessage
    let assistant: ConversationMessage
}

struct MemoryNote: Codable, Equatable, Sendable {
    let title: String
    let body: String
    let tags: [String]
}

enum MemoryProposalAction: Codable, Equatable, Sendable {
    case delete(targetDocumentID: String)
    case supersede(targetDocumentID: String, replacementDocumentID: String)
    case merge(targetDocumentID: String, replacementDocumentID: String)
}

enum MemoryProposalStatus: String, Codable, Sendable {
    case pending
    case approved
    case rejected
}

enum MemoryProposalDecision: Sendable {
    case approve
    case reject
}

struct MemoryChangeProposal: Codable, Equatable, Sendable {
    let id: String
    let action: MemoryProposalAction
    let reason: String
    let createdAt: Date
    let status: MemoryProposalStatus
}

struct MemoryRollbackSnapshot: Codable, Equatable, Sendable {
    let changeID: String
    let documentID: String
    let beforeMarkdown: String
    let createdAt: Date
    let revertedAt: Date?
}

struct MemoryDistillationWatermark: Codable, Equatable, Sendable {
    let messageID: String
    let contentHash: String
}

protocol MemoryStoreProtocol: Sendable {
    /// Returns the current session ID, creating a new session after the idle timeout.
    func rotateSessionIfIdle(at date: Date, idleTimeout: TimeInterval) async throws -> String
    /// Returns turns in chronological order within both the turn and token budgets.
    func recentContext(sessionID: String, maxTurns: Int, maxTokens: Int) async throws -> [ConversationTurn]
    /// On success, the one-turn record is available to search.
    func recordTurn(_ turn: ConversationTurn) async throws
    /// Returns a stable document ID once the note is available to search.
    func saveNote(_ note: MemoryNote) async throws -> String
    /// Stores the extracted text locally and returns its searchable document ID.
    func createQuickMemoryCard(from extractedText: String) async throws -> String
    /// Searches active documents. Superseded documents are excluded.
    func search(_ query: String, limit: Int) async throws -> [MemorySearchHit]
    func coreMemoryMarkdown() async throws -> String
    /// Saves the user's edits to the full MEMORY.md document.
    func updateCoreMemoryByUser(_ markdown: String) async throws
    /// Replaces only the AI summary in MEMORY.md and preserves the USER_PINNED block byte for byte.
    func updateCoreMemorySummaryByAI(_ summaryMarkdown: String) async throws
    func documentMarkdown(id: String) async throws -> String
    /// Rejects writes to MEMORY.md. Use the role-specific core memory methods.
    func updateDocumentMarkdown(id: String, markdown: String) async throws
    func syncExternalChange(at url: URL) async throws
    func rebuildIndex() async throws
    /// Called after the user confirms clearing memory in Settings.
    func clearAllMemories() async throws

    func distillationWatermark() async throws -> MemoryDistillationWatermark?
    func setDistillationWatermark(_ watermark: MemoryDistillationWatermark) async throws
    func submitProposal(action: MemoryProposalAction, reason: String) async throws -> MemoryChangeProposal
    func proposals(status: MemoryProposalStatus?, limit: Int) async throws -> [MemoryChangeProposal]
    func resolveProposal(id: String, decision: MemoryProposalDecision) async throws -> MemoryChangeProposal
    func recentAIChanges(limit: Int) async throws -> [MemoryRollbackSnapshot]
    func rollbackAIChange(id: String) async throws
}
