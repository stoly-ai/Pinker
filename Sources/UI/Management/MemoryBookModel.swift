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
    let uninstallNote = MemoryMaintenanceCopy.uninstall
    private let store: any MemoryStoreProtocol
    let memoryDirectory: URL
    var reveal: (URL) -> Void = { _ in }

    init(store: any MemoryStoreProtocol, memoryDirectory: URL) {
        self.store = store
        self.memoryDirectory = memoryDirectory
    }

    func search() async {
        do {
            hits = try await store.search(query, limit: 20)
            status = hits.isEmpty ? "没有找到相关记忆" : "找到 \(hits.count) 条"
        } catch {
            status = error.localizedDescription
        }
    }

    func openCore() async {
        do {
            let markdown = try await store.coreMemoryMarkdown()
            let parts = CoreMemorySections.split(markdown)
            pinnedText = parts.pinned
            summaryText = parts.summary
            editingCore = true
            editingDocumentID = MarkdownMemoryStore.coreDocumentID
            status = "上面是你钉住的内容，下面是 AI 摘要。保存时两块会分开写回。"
        } catch {
            status = error.localizedDescription
        }
    }

    func open(_ hit: MemorySearchHit) async {
        if hit.documentID == MarkdownMemoryStore.coreDocumentID || hit.relativePath == MarkdownMemoryStore.coreDocumentID {
            await openCore()
            return
        }
        do {
            noteText = try await store.documentMarkdown(id: hit.documentID)
            editingCore = false
            editingDocumentID = hit.documentID
            status = "\(hit.kind.rawValue) · \(hit.relativePath)"
        } catch {
            status = error.localizedDescription
        }
    }

    func save() async {
        do {
            if editingCore {
                try await store.updateCoreMemoryByUser(CoreMemorySections.join(pinned: pinnedText, summary: summaryText))
                status = "已保存核心印象"
            } else if let editingDocumentID {
                try await store.updateDocumentMarkdown(id: editingDocumentID, markdown: noteText)
                status = "已保存这篇记忆"
            }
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
}
