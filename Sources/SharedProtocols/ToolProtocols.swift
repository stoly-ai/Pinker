import Foundation

enum ToolName: String, Codable, Hashable, Sendable {
    case organizeDesktop = "organize_desktop"
    case saveNote = "save_note"
    case arrangeWindows = "arrange_windows"
}

enum ToolRisk: String, Codable, Sendable {
    case low
    case medium
}

enum ToolConfirmationPolicy: String, Codable, Sendable {
    case none
    case clickRequired
}

struct ToolDefinition: Sendable {
    let name: ToolName
    let description: String
    let inputSchemaJSON: String
    let risk: ToolRisk
    let confirmation: ToolConfirmationPolicy
}

protocol ToolRegistryProtocol: Sendable {
    func definition(for name: ToolName) -> ToolDefinition?
}

enum WindowArrangement: String, Codable, Sendable {
    case leftHalf = "left_half"
    case rightHalf = "right_half"
    case maximize
    case restore
}

enum ToolRequest: Sendable {
    case organizeDesktop
    case saveNote(MemoryNote)
    case arrangeWindows(WindowArrangement)
}

struct DesktopMove: Codable, Equatable, Sendable {
    let source: URL
    let destination: URL
}

struct DesktopSkippedItem: Codable, Equatable, Sendable {
    let source: URL
    let reason: String
}

struct DesktopOrganizationPlan: Codable, Equatable, Sendable {
    let id: UUID
    let expiresAt: Date
    let moves: [DesktopMove]
    let skipped: [DesktopSkippedItem]
}

enum DesktopMoveStatus: Codable, Equatable, Sendable {
    case pending
    case moved(contentHash: String)
    case skipped(reason: String)
    case failed(reason: String)
    case reverted
}

struct DesktopUndoEntry: Codable, Equatable, Sendable {
    let move: DesktopMove
    /// Persisted before moving the file, including while the entry is pending.
    let expectedSourceHash: String
    let status: DesktopMoveStatus
}

struct DesktopUndoLog: Codable, Equatable, Sendable {
    let transactionID: UUID
    let createdAt: Date
    let entries: [DesktopUndoEntry]
}

enum DesktopConfirmationSource: Sendable {
    case uiClick
}

enum DesktopUndoOutcome: Equatable, Sendable {
    case restored
    case skippedConflict(reason: String)
    case failed(reason: String)
}

struct DesktopUndoResult: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let move: DesktopMove
        let outcome: DesktopUndoOutcome
    }

    let transactionID: UUID
    let entries: [Entry]
}

enum ToolResult: Equatable, Sendable {
    case desktopPreview(DesktopOrganizationPlan)
    case noteSaved(documentID: String)
    case windowsArranged(WindowArrangement)
}

protocol ToolExecutorProtocol: Sendable {
    /// A desktop request returns a preview without moving any files.
    func execute(_ request: ToolRequest) async throws -> ToolResult
}

protocol DesktopTransactionHistoryProtocol: Sendable {
    /// Returns the newest persisted transactions first, including recoverable pending entries.
    func recentDesktopTransactions(limit: Int) async throws -> [DesktopUndoLog]
    /// Leaves files untouched on conflict and reports the result for each affected file.
    func undoDesktopTransaction(id: UUID) async throws -> DesktopUndoResult
}

/// Inject this capability only into the desktop preview's confirm button.
protocol DesktopPlanConfirmationProtocol: Sendable {
    /// Atomically consumes the preview ID before moving files. Rejects expired or consumed IDs.
    func confirmDesktopPlan(previewID: UUID, source: DesktopConfirmationSource) async throws -> DesktopUndoLog
}
