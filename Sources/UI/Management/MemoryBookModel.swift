import Foundation
import Observation

@MainActor
@Observable
final class MemoryBookModel {
    var query = ""
    var hits: [MemorySearchHit] = []
    var pinnedText = ""
    var summaryText = ""
    var noteText = ""
    var editingCore = false
    var editingDocumentID: String?
    var proposals: [MemoryChangeProposal] = []
    var changes: [MemoryRollbackSnapshot] = []
    var status = ""
    var confirmClear = false
    private var clearArmed = false
    private var coreOriginalHash: String?
    private var openedPinned = ""
    private var openedSummary = ""
    private var searchGeneration = 0
    private var openGeneration = 0
    let uninstallNote = MemoryMaintenanceCopy.uninstall
    private let store: any MemoryStoreProtocol
    private let commitCoreMemory: (@Sendable (String, String) async throws -> Void)?
    private let coreSaver = CoreMemorySaveCoordinator()
    let memoryDirectory: URL
    var reveal: (URL) -> Void = { _ in }

    init(store: any MemoryStoreProtocol, memoryDirectory: URL,
         commitCoreMemory: (@Sendable (String, String) async throws -> Void)? = nil) {
        self.store = store
        self.memoryDirectory = memoryDirectory
        self.commitCoreMemory = commitCoreMemory
    }

    func search() async {
        searchGeneration += 1
        let token = searchGeneration
        do {
            let next = try await store.search(query, limit: 20)
            guard token == searchGeneration else { return }
            hits = next
            status = hits.isEmpty ? "没有找到相关记忆" : "找到 \(hits.count) 条"
        } catch {
            guard token == searchGeneration else { return }
            status = error.localizedDescription
        }
    }

    func openCore() async {
        do {
            let markdown = try await store.coreMemoryMarkdown()
            let parts = try CoreMemoryDocument.parse(markdown)
            pinnedText = parts.pinned
            summaryText = parts.summary
            openedPinned = parts.pinned
            openedSummary = parts.summary
            coreOriginalHash = CoreMemoryDigest.sha256(markdown)
            editingCore = true
            editingDocumentID = MarkdownMemoryStore.coreDocumentID
            status = "上面是你钉住的内容，下面是 AI 摘要。保存时只改动你编辑过的那一段。"
        } catch is CoreMemoryEditError {
            editingCore = false
            editingDocumentID = nil
            coreOriginalHash = nil
            status = "MEMORY.md 的标记损坏或缺失，没有保存。"
        } catch {
            status = error.localizedDescription
        }
    }

    func open(_ hit: MemorySearchHit) async {
        if hit.documentID == MarkdownMemoryStore.coreDocumentID || hit.relativePath == MarkdownMemoryStore.coreDocumentID {
            await openCore()
            return
        }
        openGeneration += 1
        let token = openGeneration
        do {
            let markdown = try await store.documentMarkdown(id: hit.documentID)
            guard token == openGeneration else { return }
            noteText = markdown
            editingCore = false
            editingDocumentID = hit.documentID
            status = "\(hit.kind.rawValue) · \(hit.relativePath)"
        } catch {
            guard token == openGeneration else { return }
            status = error.localizedDescription
        }
    }

    func save() async {
        do {
            if editingCore {
                guard let hash = coreOriginalHash else {
                    status = "MEMORY.md 的标记损坏或缺失，没有保存。"
                    return
                }
                let merged = try await commitEditedCore(
                    expectedHash: hash, pinned: pinnedText, summary: summaryText,
                    openedPinned: self.openedPinned, openedSummary: self.openedSummary
                )
                coreOriginalHash = CoreMemoryDigest.sha256(merged)
                openedPinned = pinnedText
                openedSummary = summaryText
                status = "已保存核心印象"
            } else if let editingDocumentID {
                try await store.updateDocumentMarkdown(id: editingDocumentID, markdown: noteText)
                status = "已保存这篇记忆"
            }
        } catch CoreMemoryEditError.conflict, MemoryStoreError.rollbackConflict {
            status = "这篇内容在你打开之后又被修改了，没有覆盖。"
        } catch is CoreMemoryEditError {
            status = "MEMORY.md 的标记损坏或缺失，没有保存。"
        } catch {
            status = error.localizedDescription
        }
    }

    func reloadProposals() async {
        do {
            proposals = try await store.proposals(status: .pending, limit: 50)
        } catch {
            status = error.localizedDescription
        }
    }

    func decide(_ id: String, _ decision: MemoryProposalDecision) async {
        do {
            _ = try await store.resolveProposal(id: id, decision: decision)
            await reloadProposals()
            status = decision == .approve ? "已批准" : "已拒绝"
        } catch {
            status = error.localizedDescription
        }
    }

    func reloadChanges() async {
        do {
            changes = try await store.recentAIChanges(limit: 30)
        } catch {
            status = error.localizedDescription
        }
    }

    func rollback(_ id: String) async {
        do {
            try await store.rollbackAIChange(id: id)
            await reloadChanges()
            status = "已回滚"
        } catch {
            status = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func requestClear() {
        clearArmed = true
        confirmClear = true
        status = "再确认一次才会清空所有记忆"
    }

    func confirmClearAll() async {
        guard clearArmed else { return }
        clearArmed = false
        confirmClear = false
        do {
            try await store.clearAllMemories()
            hits = []
            pinnedText = ""
            summaryText = ""
            noteText = ""
            proposals = []
            changes = []
            status = "已清空所有记忆"
        } catch {
            status = error.localizedDescription
        }
    }

    func rebuild() async {
        do {
            try await store.rebuildIndex()
            status = "索引已重建"
        } catch {
            status = error.localizedDescription
        }
    }

    func revealInFinder() {
        reveal(memoryDirectory)
    }

    private func commitEditedCore(expectedHash: String, pinned: String, summary: String,
                                  openedPinned: String, openedSummary: String) async throws -> String {
        let store = store
        if let commitCoreMemory {
            let current = try await store.coreMemoryMarkdown()
            let merged = try CoreMemoryDocument.merge(
                original: current, pinned: pinned, summary: summary,
                openedPinned: openedPinned, openedSummary: openedSummary
            )
            try await commitCoreMemory(merged, expectedHash)
            return merged
        }
        return try await coreSaver.commit(expectedHash: expectedHash) {
            try await store.coreMemoryMarkdown()
        } write: { merged in
            try await store.updateCoreMemoryByUser(merged)
        } build: { current in
            try CoreMemoryDocument.merge(
                original: current, pinned: pinned, summary: summary,
                openedPinned: openedPinned, openedSummary: openedSummary
            )
        }
    }
}

actor CoreMemorySaveCoordinator {
    func commit(expectedHash: String, read: @Sendable () async throws -> String,
                write: @Sendable (String) async throws -> Void,
                build: @Sendable (String) throws -> String) async throws -> String {
        let current = try await read()
        guard CoreMemoryDigest.sha256(current) == expectedHash else { throw CoreMemoryEditError.conflict }
        let merged = try build(current)
        let latest = try await read()
        guard latest == current else { throw CoreMemoryEditError.conflict }
        try await write(merged)
        return merged
    }
}
