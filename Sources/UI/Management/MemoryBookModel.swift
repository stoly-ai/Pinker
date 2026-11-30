import Foundation
import Observation

enum MemoryBookTab: String, CaseIterable, Identifiable {
    case aboutMe = "关于我"
    case todos = "待办备忘"
    case reviewCards = "复习卡片"

    var id: String { rawValue }
}

struct AboutMeEntryView: Identifiable, Equatable, Sendable {
    let id: String
    var text: String
    var category: String
    var updatedAt: Date
    var versionHash: String? = nil
}

struct TodoItemView: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var dueAt: Date?
    var isCompleted: Bool
}

struct ReviewCardView: Identifiable, Equatable, Sendable {
    let id: String
    var topic: String
    var prompt: String
    var nextReviewAt: Date
    var mastered: Bool
}

struct MemoryBookDataProvider: Sendable {
    var loadAboutMe: @Sendable () async throws -> [AboutMeEntryView] = { [] }
    var addAboutMe: @Sendable (String) async throws -> AboutMeEntryView
    var updateAboutMe: @Sendable (String, String, String?) async throws -> Void = { _, _, _ in }
    var deleteAboutMe: @Sendable (String) async throws -> Void = { _ in }
    var undoLastConsolidation: @Sendable () async throws -> Bool = { false }

    var loadTodos: @Sendable () async throws -> [TodoItemView] = { [] }
    var addTodo: @Sendable (String, Date?) async throws -> TodoItemView
    var toggleTodo: @Sendable (String) async throws -> Void = { _ in }
    var deleteTodo: @Sendable (String) async throws -> Void = { _ in }

    var loadReviewCards: @Sendable () async throws -> [ReviewCardView] = { [] }
    var markReviewMastered: @Sendable (String) async throws -> Void = { _ in }
    var deleteReviewCard: @Sendable (String) async throws -> Void = { _ in }
    var clearAll: @Sendable () async throws -> Void = {}
    var loadReadErrors: @Sendable () async -> [String: String] = { [:] }

    static func inMemory(
        aboutMe: [AboutMeEntryView] = [],
        todos: [TodoItemView] = [],
        reviewCards: [ReviewCardView] = []
    ) -> MemoryBookDataProvider {
        let box = InMemoryMemoryBookBox(aboutMe: aboutMe, todos: todos, reviewCards: reviewCards)
        return MemoryBookDataProvider(
            loadAboutMe: { await box.listAboutMe() },
            addAboutMe: { text in await box.addAboutMe(text) },
            updateAboutMe: { id, text, _ in await box.updateAboutMe(id: id, text: text) },
            deleteAboutMe: { id in await box.deleteAboutMe(id: id) },
            undoLastConsolidation: { await box.undoLastConsolidation() },
            loadTodos: { await box.listTodos() },
            addTodo: { title, dueAt in await box.addTodo(title: title, dueAt: dueAt) },
            toggleTodo: { id in await box.toggleTodo(id: id) },
            deleteTodo: { id in await box.deleteTodo(id: id) },
            loadReviewCards: { await box.listReviewCards() },
            markReviewMastered: { id in await box.markReviewMastered(id: id) },
            deleteReviewCard: { id in await box.deleteReviewCard(id: id) },
            clearAll: { await box.clearAll() }
        )
    }
}

private actor InMemoryMemoryBookBox {
    var aboutMe: [AboutMeEntryView]
    var todos: [TodoItemView]
    var reviewCards: [ReviewCardView]
    var previousAboutMe: [AboutMeEntryView]?

    init(aboutMe: [AboutMeEntryView], todos: [TodoItemView], reviewCards: [ReviewCardView]) {
        self.aboutMe = aboutMe
        self.todos = todos
        self.reviewCards = reviewCards
    }

    func listAboutMe() -> [AboutMeEntryView] { aboutMe }
    func addAboutMe(_ text: String) -> AboutMeEntryView {
        let item = AboutMeEntryView(id: UUID().uuidString, text: text, category: "preference", updatedAt: Date())
        aboutMe.insert(item, at: 0)
        return item
    }
    func updateAboutMe(id: String, text: String) {
        guard let idx = aboutMe.firstIndex(where: { $0.id == id }) else { return }
        aboutMe[idx].text = text
        aboutMe[idx].updatedAt = Date()
    }
    func deleteAboutMe(id: String) { aboutMe.removeAll { $0.id == id } }
    func undoLastConsolidation() -> Bool {
        guard let prev = previousAboutMe else { return false }
        aboutMe = prev
        previousAboutMe = nil
        return true
    }

    func listTodos() -> [TodoItemView] { todos }
    func addTodo(title: String, dueAt: Date?) -> TodoItemView {
        let item = TodoItemView(id: UUID().uuidString, title: title, dueAt: dueAt, isCompleted: false)
        todos.insert(item, at: 0)
        return item
    }
    func toggleTodo(id: String) {
        guard let idx = todos.firstIndex(where: { $0.id == id }) else { return }
        todos[idx].isCompleted.toggle()
    }
    func deleteTodo(id: String) { todos.removeAll { $0.id == id } }

    func listReviewCards() -> [ReviewCardView] { reviewCards }
    func markReviewMastered(id: String) {
        guard let idx = reviewCards.firstIndex(where: { $0.id == id }) else { return }
        reviewCards[idx].mastered = true
    }
    func deleteReviewCard(id: String) { reviewCards.removeAll { $0.id == id } }

    func clearAll() {
        aboutMe.removeAll()
        todos.removeAll()
        reviewCards.removeAll()
        previousAboutMe = nil
    }
}

@MainActor
@Observable
final class MemoryBookModel {
    var selectedTab: MemoryBookTab = .aboutMe
    var query = ""
    var aboutMeEntries: [AboutMeEntryView] = []
    var todos: [TodoItemView] = []
    var reviewCards: [ReviewCardView] = []
    var newAboutMeText = ""
    var newTodoTitle = ""
    var editingAboutMeID: String?
    var editingAboutMeText = ""
    var editingAboutMeVersionHash: String? = nil
    var status = ""
    var confirmClear = false
    private var clearArmed = false

    private let store: any MemoryStoreProtocol
    private let provider: MemoryBookDataProvider
    let memoryDirectory: URL
    var reveal: (URL) -> Void = { _ in }

    init(store: any MemoryStoreProtocol, memoryDirectory: URL,
         commitCoreMemory: (@Sendable (String, String) async throws -> Void)? = nil,
         provider: MemoryBookDataProvider? = nil) {
        self.store = store
        self.memoryDirectory = memoryDirectory
        self.provider = provider ?? .inMemory()
    }

    var filteredAboutMe: [AboutMeEntryView] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return aboutMeEntries }
        return aboutMeEntries.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var filteredTodos: [TodoItemView] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return todos }
        return todos.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var filteredReviewCards: [ReviewCardView] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return reviewCards }
        return reviewCards.filter {
            $0.topic.localizedCaseInsensitiveContains(q) || $0.prompt.localizedCaseInsensitiveContains(q)
        }
    }

    func loadAll() async {
        var errors: [String] = []
        do { aboutMeEntries = try await provider.loadAboutMe() } catch { errors.append(error.localizedDescription) }
        do { todos = try await provider.loadTodos() } catch { errors.append(error.localizedDescription) }
        do { reviewCards = try await provider.loadReviewCards() } catch { errors.append(error.localizedDescription) }
        let readErrors = await provider.loadReadErrors()
        if !readErrors.isEmpty {
            errors.append(contentsOf: readErrors.map { "\($0.key): \($0.value)" })
        }
        if !errors.isEmpty {
            status = errors.joined(separator: "；")
        }
    }

    func addAboutMe() async {
        let text = newAboutMeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            let item = try await provider.addAboutMe(text)
            aboutMeEntries.insert(item, at: 0)
            newAboutMeText = ""
            status = "已记下关于你的信息"
        } catch {
            status = error.localizedDescription
        }
    }

    func beginEditAboutMe(_ entry: AboutMeEntryView) {
        editingAboutMeID = entry.id
        editingAboutMeText = entry.text
        // 固定打开编辑那一刻的版本，后台刷新后旧草稿不会拿到新版本而绕过校验。
        editingAboutMeVersionHash = entry.versionHash
    }

    func cancelEditAboutMe() {
        editingAboutMeID = nil
        editingAboutMeText = ""
        editingAboutMeVersionHash = nil
    }

    func saveEditAboutMe() async {
        guard let id = editingAboutMeID else { return }
        let text = editingAboutMeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let expectedHash = editingAboutMeVersionHash
        do {
            try await provider.updateAboutMe(id, text, expectedHash)
            aboutMeEntries = try await provider.loadAboutMe()
            editingAboutMeID = nil
            editingAboutMeText = ""
            editingAboutMeVersionHash = nil
            status = "已更新"
        } catch {
            // 冲突或保存失败时保留草稿，避免用户输入丢失，并提示该条记忆已被更新。
            if let storeError = error as? MemoryStoreError, storeError == .versionConflict {
                status = "这条记忆已有更新，请刷新后再保存；你的草稿已保留"
            } else {
                status = error.localizedDescription
            }
        }
    }

    func deleteAboutMe(_ id: String) async {
        do {
            try await provider.deleteAboutMe(id)
            aboutMeEntries.removeAll { $0.id == id }
            if editingAboutMeID == id {
                cancelEditAboutMe()
            }
            status = "已删除"
        } catch {
            status = error.localizedDescription
        }
    }

    func undoLastConsolidation() async {
        do {
            let ok = try await provider.undoLastConsolidation()
            if ok {
                aboutMeEntries = try await provider.loadAboutMe()
                status = "已撤销上次整理"
            } else {
                status = "没有可撤销的整理记录"
            }
        } catch {
            status = error.localizedDescription
        }
    }

    func addTodo() async {
        let title = newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            let item = try await provider.addTodo(title, nil)
            todos.insert(item, at: 0)
            newTodoTitle = ""
            status = "已添加待办"
        } catch {
            status = error.localizedDescription
        }
    }

    func toggleTodo(_ id: String) async {
        do {
            try await provider.toggleTodo(id)
            if let idx = todos.firstIndex(where: { $0.id == id }) {
                todos[idx].isCompleted.toggle()
            }
        } catch {
            status = error.localizedDescription
        }
    }

    func deleteTodo(_ id: String) async {
        do {
            try await provider.deleteTodo(id)
            todos.removeAll { $0.id == id }
            status = "已删除待办"
        } catch {
            status = error.localizedDescription
        }
    }

    func markReviewMastered(_ id: String) async {
        do {
            try await provider.markReviewMastered(id)
            if let idx = reviewCards.firstIndex(where: { $0.id == id }) {
                reviewCards[idx].mastered = true
            }
            status = "已标记为掌握，后续不再考"
        } catch {
            status = error.localizedDescription
        }
    }

    func deleteReviewCard(_ id: String) async {
        do {
            try await provider.deleteReviewCard(id)
            reviewCards.removeAll { $0.id == id }
            status = "已删除复习卡片"
        } catch {
            status = error.localizedDescription
        }
    }

    func requestClear() {
        clearArmed = true
        confirmClear = true
    }

    func confirmClearAll() async {
        guard clearArmed else { return }
        clearArmed = false
        confirmClear = false
        do {
            try await provider.clearAll()
            try await store.clearAllMemories()
            aboutMeEntries = []
            todos = []
            reviewCards = []
            cancelEditAboutMe()
            status = "已清空所有记忆"
        } catch {
            status = error.localizedDescription
        }
    }

    func revealInFinder() {
        reveal(memoryDirectory)
    }
}
