import CryptoKit
import Foundation

enum StructuredMemoryLane: String, CaseIterable {
    case about = "about-me.json"
    case todo = "todos.json"
    case review = "review-cards.json"

    static func contains(_ path: String) -> Bool { Self(rawValue: path) != nil }
}

struct AboutMeEntry: Codable, Equatable, Identifiable, Sendable {
    enum Category: String, Codable, CaseIterable, Sendable {
        case personality, preference, status, style
    }

    var id: String = UUID().uuidString
    var text: String
    var category: Category
    var updatedAt: Date = Date()
    var versionHash: String { structuredHash(self) }
}

struct TodoItem: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var title: String
    var dueAt: Date? = nil
    var isCompleted = false
    var remindedAt: Date? = nil
    var createdAt: Date = Date()
    var versionHash: String { structuredHash(self) }
}

struct ReviewCard: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var topic: String
    var question: String
    var answer: String
    var stage = 0
    var nextReviewAt: Date
    var mastered = false
    var versionHash: String { structuredHash(self) }
}

private func structuredHash<T: Encodable>(_ entry: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let bytes = try? encoder.encode(entry) else { return "" }
    return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private func normalized(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private func checkedText(_ text: String, limit: Int = 4000) throws -> String {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, clean.utf8.count <= limit else { throw MemoryStoreError.invalidText }
    return clean
}

private func checkedDate(_ date: Date?) throws {
    if let date, !MemoryRanking.isUsable(date) { throw MemoryStoreError.invalidDate }
}

private struct AboutMemory: Codable {
    var entries: [AboutMeEntry] = []
    var snapshot: Snapshot? = nil

    struct Snapshot: Codable {
        var before: [AboutMeEntry]
        var after: [AboutMeEntry]
    }
}

private protocol StructuredEntry: Codable, Identifiable where ID == String {
    var versionHash: String { get }
    func document(in lane: StructuredMemoryLane) -> MemoryDocument
}

private func makeStructuredDocument(
    in lane: StructuredMemoryLane, id: String, title: String, content: String, date: Date, tags: [String] = []
) -> MemoryDocument {
    MemoryDocument(id: lane.rawValue + "#" + id, path: lane.rawValue, kind: .memory,
                   title: title, content: content, tags: tags, createdAt: date, updatedAt: date)
}

extension AboutMeEntry: StructuredEntry {
    fileprivate func document(in lane: StructuredMemoryLane) -> MemoryDocument {
        makeStructuredDocument(in: lane, id: id, title: text, content: text, date: updatedAt, tags: [category.rawValue])
    }
}

extension TodoItem: StructuredEntry {
    fileprivate func document(in lane: StructuredMemoryLane) -> MemoryDocument {
        makeStructuredDocument(in: lane, id: id, title: title, content: title, date: createdAt)
    }
}

extension ReviewCard: StructuredEntry {
    fileprivate func document(in lane: StructuredMemoryLane) -> MemoryDocument {
        makeStructuredDocument(in: lane, id: id, title: topic, content: question + "\n" + answer, date: nextReviewAt)
    }
}

extension MarkdownMemoryStore {
    func listAboutMe() async throws -> [AboutMeEntry] {
        try withStructuredMemory { try aboutMemory().entries }
    }

    @discardableResult
    func upsertAboutMe(_ entry: AboutMeEntry, expectedClearGeneration: Int? = nil) async throws -> AboutMeEntry {
        try editAbout(entry, expectedHash: nil, generation: expectedClearGeneration)
    }

    @discardableResult
    func updateAboutMe(_ entry: AboutMeEntry, expectedHash: String) async throws -> AboutMeEntry {
        try editAbout(entry, expectedHash: expectedHash, generation: nil)
    }

    private func editAbout(_ entry: AboutMeEntry, expectedHash: String?, generation: Int?) throws -> AboutMeEntry {
        try withStructuredMemory(generation: generation) {
            var value = try aboutMemory()
            var entry = entry
            entry.text = try checkedText(entry.text)
            try checkedDate(entry.updatedAt)
            if let index = value.entries.firstIndex(where: { $0.id == entry.id }) {
                try checkVersion(value.entries[index], expectedHash)
                if value.entries[index] == entry { return entry }
                value.entries[index] = entry
            } else {
                guard expectedHash == nil else { throw MemoryStoreError.versionConflict }
                value.entries.append(entry)
            }
            try saveAbout(value)
            return entry
        }
    }

    func deleteAboutMe(id: String, expectedHash: String? = nil) async throws {
        try withStructuredMemory {
            var value = try aboutMemory()
            guard let index = value.entries.firstIndex(where: { $0.id == id }) else { return }
            try checkVersion(value.entries[index], expectedHash)
            value.entries.remove(at: index)
            try saveAbout(value)
        }
    }

    func captureAboutStyle(_ text: String, at date: Date, expectedClearGeneration: Int) async throws -> AboutMeEntry? {
        try withStructuredMemory(generation: expectedClearGeneration) {
            var value = try aboutMemory()
            let text = try checkedText(text)
            try checkedDate(date)
            guard !value.entries.contains(where: { $0.category == .style && normalized($0.text) == normalized(text) }) else {
                return nil
            }
            let entry = AboutMeEntry(text: text, category: .style, updatedAt: date)
            value.entries.append(entry)
            try saveAbout(value)
            return entry
        }
    }

    func captureTodo(title: String, dueAt: Date?, at date: Date, expectedClearGeneration: Int) async throws -> TodoItem? {
        try mutate(.todo, generation: expectedClearGeneration) { (items: inout [TodoItem]) in
            let title = try checkedText(title, limit: 1024)
            try checkedDate(date)
            try checkedDate(dueAt)
            guard !items.contains(where: { !$0.isCompleted && normalized($0.title) == normalized(title) }) else {
                return nil
            }
            let item = TodoItem(title: title, dueAt: dueAt, createdAt: date)
            items.append(item)
            return item
        }
    }

    func listTodos() async throws -> [TodoItem] {
        try withStructuredMemory { try loadStructured(.todo, default: []) }
    }

    @discardableResult
    func addTodo(_ item: TodoItem, expectedClearGeneration: Int? = nil) async throws -> TodoItem {
        try mutate(.todo, generation: expectedClearGeneration) { (items: inout [TodoItem]) in
            var item = item
            item.title = try checkedText(item.title, limit: 1024)
            try checkedDate(item.createdAt)
            try checkedDate(item.dueAt)
            try checkedDate(item.remindedAt)
            guard !items.contains(where: { $0.id == item.id }) else { throw MemoryStoreError.versionConflict }
            items.append(item)
            return item
        }
    }

    @discardableResult
    func addTodo(title: String, dueAt: Date? = nil, createdAt: Date = Date()) async throws -> TodoItem {
        try await addTodo(TodoItem(title: title, dueAt: dueAt, createdAt: createdAt))
    }

    @discardableResult
    func updateTodo(_ item: TodoItem, expectedHash: String) async throws -> TodoItem {
        try change(.todo, id: item.id, expectedHash: expectedHash) { (current: inout TodoItem) in
            current.title = try checkedText(item.title, limit: 1024)
            try checkedDate(item.dueAt)
            if current.dueAt != item.dueAt { current.remindedAt = nil }
            current.dueAt = item.dueAt
        }
    }

    @discardableResult
    func toggleComplete(id: String, expectedHash: String? = nil) async throws -> TodoItem {
        try change(.todo, id: id, expectedHash: expectedHash) { (item: inout TodoItem) in
            item.isCompleted.toggle()
            if !item.isCompleted { item.remindedAt = nil }
        }
    }

    @discardableResult
    func markCompleted(matchingText text: String, expectedClearGeneration: Int? = nil) async throws -> TodoItem? {
        try mutate(.todo, generation: expectedClearGeneration) { (items: inout [TodoItem]) in
            guard let index = uniqueMatch(text, in: items.indices.filter { !items[$0].isCompleted },
                                          textAt: { items[$0].title }) else { return nil }
            items[index].isCompleted = true
            return items[index]
        }
    }

    @discardableResult
    func markReminded(id: String, at date: Date) async throws -> TodoItem {
        try checkedDate(date)
        return try change(.todo, id: id, expectedHash: nil) { (item: inout TodoItem) in
            if !item.isCompleted, let due = item.dueAt, due <= date, item.remindedAt == nil {
                item.remindedAt = date
            }
        }
    }

    func deleteTodo(id: String, expectedHash: String? = nil) async throws {
        try mutate(.todo) { (items: inout [TodoItem]) in try remove(id, expectedHash, from: &items) }
    }

    func dueItems(at date: Date) async throws -> [TodoItem] {
        try await listTodos().filter { !$0.isCompleted && $0.remindedAt == nil && ($0.dueAt.map { $0 <= date } ?? false) }
            .sorted { ($0.dueAt ?? date, $0.id) < ($1.dueAt ?? date, $1.id) }
    }

    func listReviewCards() async throws -> [ReviewCard] {
        try withStructuredMemory { try loadStructured(.review, default: []) }
    }

    @discardableResult
    func addReviewCard(
        topic: String, question: String, answer: String, at date: Date = Date(),
        expectedClearGeneration: Int? = nil
    ) async throws -> ReviewCard {
        guard let card = try await insertReviewCard(
            topic: topic, question: question, answer: answer, at: date,
            expectedClearGeneration: expectedClearGeneration, returnExisting: true
        ) else { throw MemoryStoreError.invalidText }
        return card
    }

    func insertReviewCard(
        topic: String, question: String, answer: String, at date: Date,
        expectedClearGeneration: Int?, returnExisting: Bool = false
    ) async throws -> ReviewCard? {
        try mutate(.review, generation: expectedClearGeneration) { (cards: inout [ReviewCard]) in
            let card = ReviewCard(topic: try checkedText(topic, limit: 512),
                                  question: try checkedText(question), answer: try checkedText(answer),
                                  nextReviewAt: try reviewDate(after: 1, from: date))
            if let existing = cards.first(where: { normalized($0.topic) == normalized(card.topic) }) {
                return returnExisting ? existing : nil
            }
            cards.append(card)
            return card
        }
    }

    @discardableResult
    func updateReviewCard(_ card: ReviewCard, expectedHash: String) async throws -> ReviewCard {
        try change(.review, id: card.id, expectedHash: expectedHash) { (current: inout ReviewCard) in
            current.topic = try checkedText(card.topic, limit: 512)
            current.question = try checkedText(card.question)
            current.answer = try checkedText(card.answer)
        }
    }

    func dueCards(at date: Date, limit: Int) async throws -> [ReviewCard] {
        try await Array(listReviewCards().filter { !$0.mastered && $0.stage < 3 && $0.nextReviewAt <= date }
            .sorted { ($0.nextReviewAt, $0.id) < ($1.nextReviewAt, $1.id) }.prefix(max(0, limit)))
    }

    @discardableResult
    func recordReviewed(id: String, at date: Date) async throws -> ReviewCard {
        try checkedDate(date)
        return try change(.review, id: id, expectedHash: nil) { (card: inout ReviewCard) in
            guard !card.mastered, card.nextReviewAt <= date else { return }
            switch card.stage {
            case 0: card.nextReviewAt = try reviewDate(after: 3, from: date)
            case 1: card.nextReviewAt = try reviewDate(after: 7, from: date)
            default: card.mastered = true
            }
            card.stage = min(3, max(0, card.stage) + 1)
        }
    }

    @discardableResult
    func markMastered(id: String) async throws -> ReviewCard {
        try change(.review, id: id, expectedHash: nil) { (card: inout ReviewCard) in
            card.stage = 3
            card.mastered = true
        }
    }

    @discardableResult
    func markMastered(matchingTopic text: String, expectedClearGeneration: Int? = nil) async throws -> ReviewCard? {
        try mutate(.review, generation: expectedClearGeneration) { (cards: inout [ReviewCard]) in
            guard let index = uniqueMatch(text, in: cards.indices.filter { !cards[$0].mastered },
                                          textAt: { cards[$0].topic }) else { return nil }
            cards[index].stage = 3
            cards[index].mastered = true
            return cards[index]
        }
    }

    func deleteReviewCard(id: String, expectedHash: String? = nil) async throws {
        try mutate(.review) { (cards: inout [ReviewCard]) in try remove(id, expectedHash, from: &cards) }
    }

    @discardableResult
    func undoLastConsolidation() async throws -> Bool {
        try withStructuredMemory {
            var value = try aboutMemory()
            guard let snapshot = value.snapshot else { return false }
            let before = Dictionary(snapshot.before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let after = Dictionary(snapshot.after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var current = Dictionary(value.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
                guard current[id] == after[id] else { throw MemoryStoreError.versionConflict }
                current[id] = before[id]
            }
            let order = snapshot.before.map(\.id) + value.entries.map(\.id)
            value.entries = order.compactMap { current.removeValue(forKey: $0) }
            value.snapshot = nil
            try saveAbout(value)
            return true
        }
    }

    func applyAboutConsolidation(
        _ entries: [AboutMeEntry], baseline: [AboutMeEntry], expectedClearGeneration: Int
    ) async throws -> Int {
        try withStructuredMemory(generation: expectedClearGeneration) {
            var value = try aboutMemory()
            guard value.entries == baseline else { throw MemoryStoreError.versionConflict }
            let changed = entries.filter { !baseline.contains($0) }.count +
                baseline.filter { old in !entries.contains { $0.id == old.id } }.count
            guard changed > 0 else { return 0 }
            value.snapshot = AboutMemory.Snapshot(before: baseline, after: entries)
            value.entries = entries
            try saveAbout(value)
            return changed
        }
    }

    func structuredDocuments(_ lane: StructuredMemoryLane) throws -> [MemoryDocument] {
        switch lane {
        case .about: return try aboutMemory().entries.map { $0.document(in: lane) }
        case .todo:
            let items: [TodoItem] = try loadStructured(lane, default: [])
            return items.map { $0.document(in: lane) }
        case .review:
            let cards: [ReviewCard] = try loadStructured(lane, default: [])
            return cards.map { $0.document(in: lane) }
        }
    }

    private func aboutMemory() throws -> AboutMemory { try loadStructured(.about, default: AboutMemory()) }

    private func saveAbout(_ value: AboutMemory) throws {
        try saveStructured(value, lane: .about, documents: value.entries.map { $0.document(in: .about) })
    }

    private func mutate<E: StructuredEntry & Equatable, R>(
        _ lane: StructuredMemoryLane, generation: Int? = nil, _ body: (inout [E]) throws -> R
    ) throws -> R {
        try withStructuredMemory(generation: generation) {
            let previous: [E] = try loadStructured(lane, default: [])
            var entries = previous
            let result = try body(&entries)
            if entries != previous {
                try saveStructured(entries, lane: lane, documents: entries.map { $0.document(in: lane) })
            }
            return result
        }
    }

    private func change<E: StructuredEntry & Equatable>(
        _ lane: StructuredMemoryLane, id: String, expectedHash: String?, _ body: (inout E) throws -> Void
    ) throws -> E {
        try mutate(lane) { (entries: inout [E]) in
            guard let index = entries.firstIndex(where: { $0.id == id }) else {
                throw expectedHash == nil ? MemoryStoreError.documentNotFound : MemoryStoreError.versionConflict
            }
            try checkVersion(entries[index], expectedHash)
            try body(&entries[index])
            return entries[index]
        }
    }

    private func remove<E: StructuredEntry>(_ id: String, _ hash: String?, from entries: inout [E]) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        try checkVersion(entries[index], hash)
        entries.remove(at: index)
    }

    private func checkVersion(_ entry: some StructuredEntry, _ expectedHash: String?) throws {
        if let expectedHash, entry.versionHash != expectedHash { throw MemoryStoreError.versionConflict }
    }

    private func uniqueMatch(_ text: String, in indices: [Int], textAt: (Int) -> String) -> Int? {
        let text = normalized(text)
        guard !text.isEmpty else { return nil }
        let exact = indices.filter { normalized(textAt($0)) == text }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        guard text.count >= 2 else { return nil }
        let partial = indices.filter {
            let candidate = normalized(textAt($0))
            return candidate.count >= 2 && (candidate.contains(text) || text.contains(candidate))
        }
        return partial.count == 1 ? partial.first : nil
    }

    private func reviewDate(after days: Int, from date: Date) throws -> Date {
        try checkedDate(date)
        guard let scheduled = Calendar.current.date(byAdding: .day, value: days, to: date) else {
            throw MemoryStoreError.invalidDate
        }
        try checkedDate(scheduled)
        return scheduled
    }
}
