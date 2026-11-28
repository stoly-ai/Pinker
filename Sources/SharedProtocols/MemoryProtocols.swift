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
    let title: String
    let excerpt: String
    let matchedColumns: Set<MemorySearchColumn>
    /// A larger score ranks ahead of a smaller score.
    let score: Double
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

protocol MemoryStoreProtocol: Sendable {
    /// On success, the one-turn record is available to search.
    func recordTurn(_ turn: ConversationTurn) async throws
    /// Returns a stable document ID once the note is available to search.
    func saveNote(_ note: MemoryNote) async throws -> String
    func search(_ query: String, limit: Int) async throws -> [MemorySearchHit]
    func documentMarkdown(id: String) async throws -> String
    func updateDocumentMarkdown(id: String, markdown: String) async throws

    func submitProposal(action: MemoryProposalAction, reason: String) async throws -> MemoryChangeProposal
    func proposals(status: MemoryProposalStatus?, limit: Int) async throws -> [MemoryChangeProposal]
    func resolveProposal(id: String, decision: MemoryProposalDecision) async throws -> MemoryChangeProposal
    func recentAIChanges(limit: Int) async throws -> [MemoryRollbackSnapshot]
    func rollbackAIChange(id: String) async throws
}
