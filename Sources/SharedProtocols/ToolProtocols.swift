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

struct DesktopOrganizationPlan: Codable, Equatable, Sendable {
    let id: UUID
    let moves: [DesktopMove]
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
    /// The UI supplies the displayed preview ID only from its confirm button.
    func confirmDesktopPlan(previewID: UUID, source: DesktopConfirmationSource) async throws -> DesktopUndoLog
    func undoDesktopTransaction(id: UUID) async throws -> DesktopUndoResult
}
