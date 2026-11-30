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
    var aliases: [String]? = nil
    var versionHash: String { structuredHash(self) }
}

struct ReviewCardDraft: Codable, Sendable {
    var topic: String
    var question: String
    var answer: String
    var aliases: [String]? = nil
}

struct ReviewCardMerge: Decodable, Sendable {
    let firstID: String
    let secondID: String
    let confidence: String
}

private extension ReviewCard {
    var topicKeys: Set<String> {
        let names = ([topic] + (aliases ?? [])).flatMap { name in
            let parts = name.split(whereSeparator: { "（()）".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let hasAcronym = parts.contains {
                $0.range(of: #"^[A-Za-z][A-Za-z0-9-]{1,11}$"#, options: .regularExpression) != nil
            }
            return hasAcronym && parts.count == 2 ? [name] + parts : [name]
        }
        return Set(names.map(normalized).filter { $0.count >= 2 })
    }

    private var canonicalQuestion: (text: String, mentionsTopic: Bool) {
        let punctuation = CharacterSet(charactersIn: "?？。.!！")
        var text = normalized(question).trimmingCharacters(in: punctuation)
        var mentionsTopic = false
        for key in topicKeys.sorted(by: { ($0.count, $0) > ($1.count, $1) }) {
            let literal = NSRegularExpression.escapedPattern(for: key)
            let pattern = key.utf8.allSatisfy { $0 < 128 }
                ? "(?<![a-z0-9_])" + literal + "(?![a-z0-9_])" : literal
            let replaced = text.replacingOccurrences(of: pattern, with: "§", options: .regularExpression)
            if replaced != text { mentionsTopic = true }
            text = replaced
        }
        text = text.filter { !$0.isWhitespace }
        if ["§是什么", "什么是§", "§做什么", "§的定义", "§的定义是什么", "§定义是什么"].contains(text) {
            text = "§的定义"
        }
        return (text, mentionsTopic)
    }

    func eligibleForAutomaticMerge(with other: ReviewCard) -> Bool {
        let first = canonicalQuestion
        let second = other.canonicalQuestion
        guard first.text.count >= 3, first.text == second.text else { return false }
        if normalized(topic) == normalized(other.topic) { return true }
        let firstAnswer = normalized(answer)
        // A matching definition and substantive answer support two names for the same concept.
        return first.text == "§的定义" && first.mentionsTopic && second.mentionsTopic &&
            firstAnswer.count >= 6 && firstAnswer == normalized(other.answer)
    }

    func duplicates(_ other: ReviewCard) -> Bool {
        let punctuation = CharacterSet(charactersIn: "?？。.!！")
        let first = normalized(question).trimmingCharacters(in: punctuation)
        let second = normalized(other.question).trimmingCharacters(in: punctuation)
        return first == second && !topicKeys.isDisjoint(with: other.topicKeys)
    }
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
        var pendingID: UUID? = nil
        var reviewsBefore: [ReviewCard]? = nil
        var reviewsAfter: [ReviewCard]? = nil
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
        makeStructuredDocument(in: lane, id: id, title: topic, content: question + "\n" + answer, date: nextReviewAt, tags: aliases ?? [])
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
        expectedClearGeneration: Int?, returnExisting: Bool = false, aliases: [String]? = nil
    ) async throws -> ReviewCard? {
        try mutate(.review, generation: expectedClearGeneration) { (cards: inout [ReviewCard]) in
            let card = try makeReviewCard(ReviewCardDraft(topic: topic, question: question, answer: answer, aliases: aliases), at: date)
            if let existing = cards.first(where: { $0.duplicates(card) }) {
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
            let original = value
            value.entries = try restoring(snapshot.before, after: snapshot.after, current: value.entries)
            value.snapshot = nil
            var reviews: [ReviewCard]?
            if let before = snapshot.reviewsBefore, let after = snapshot.reviewsAfter {
                let current: [ReviewCard] = try loadStructured(.review, default: [])
                reviews = try restoring(before, after: after, current: current, preservingChanges: true)
            }
            try saveConsolidation(value, original: original, reviews: reviews)
            return true
        }
    }

    func applyStructuredConsolidation(
        _ entries: [AboutMeEntry], baseline: [AboutMeEntry], reviewBaseline: [ReviewCard],
        additions: [ReviewCardDraft], merges: [ReviewCardMerge], at date: Date, expectedClearGeneration: Int
    ) async throws -> (about: Int, added: Int, merged: Int, pendingID: UUID?) {
        try withStructuredMemory(generation: expectedClearGeneration) {
            let original = try aboutMemory()
            guard original.entries == baseline else { throw MemoryStoreError.versionConflict }
            var value = original
            let about = entries.filter { !baseline.contains($0) }.count +
                baseline.filter { old in !entries.contains { $0.id == old.id } }.count
            var added = 0
            var merged = 0
            var before: [ReviewCard] = []
            var after: [ReviewCard] = []
            // The index commits the snapshot ID and watermark together.
            let committedID = try committedStructuredConsolidationID()
            let previous = original.snapshot.flatMap { snapshot -> AboutMemory.Snapshot? in
                guard let pendingID = snapshot.pendingID, pendingID != committedID else { return nil }
                return snapshot
            }
            if !additions.isEmpty || !merges.isEmpty {
                before = try loadStructured(.review, default: [])
                after = before
                let versions = Dictionary(reviewBaseline.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let previousVersions = Dictionary(
                    (previous?.reviewsAfter ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
                )
                for merge in merges where merge.confidence == "high" && merge.firstID != merge.secondID {
                    guard let first = after.first(where: { $0.id == merge.firstID }),
                          let second = after.first(where: { $0.id == merge.secondID }),
                          versions[first.id] == first, versions[second.id] == second,
                          previousVersions[first.id].map({ $0 == first }) ?? true,
                          previousVersions[second.id].map({ $0 == second }) ?? true,
                          first.eligibleForAutomaticMerge(with: second) else { continue }
                    let firstProgress = (first.mastered ? 1 : 0, first.stage)
                    let secondProgress = (second.mastered ? 1 : 0, second.stage)
                    let keepFirst = firstProgress > secondProgress ||
                        (firstProgress == secondProgress && first.nextReviewAt <= second.nextReviewAt)
                    var keep = keepFirst ? first : second
                    let discard = keepFirst ? second : first
                    keep.aliases = cleanAliases((keep.aliases ?? []) + [discard.topic] + (discard.aliases ?? []))
                    after.removeAll { $0.id == discard.id }
                    if let index = after.firstIndex(where: { $0.id == keep.id }) { after[index] = keep }
                    merged += 1
                }
                for draft in additions {
                    guard let card = try? makeReviewCard(draft, at: date),
                          !after.contains(where: { $0.duplicates(card) }) else { continue }
                    after.append(card)
                    added += 1
                }
            }
            guard about > 0 || added > 0 || merged > 0 else { return (0, 0, 0, previous?.pendingID) }
            let reviewChanged = before != after
            let pendingID = UUID()
            let aboutBefore = try previous.map { try restoring($0.before, after: $0.after, current: baseline) }
                ?? baseline
            var reviewsBefore = previous?.reviewsBefore
            var reviewsAfter = previous?.reviewsAfter
            if reviewChanged {
                if let oldBefore = reviewsBefore, let oldAfter = reviewsAfter {
                    reviewsBefore = try restoring(oldBefore, after: oldAfter, current: before, preservingChanges: true)
                } else {
                    reviewsBefore = before
                }
                reviewsAfter = after
            }
            value.snapshot = AboutMemory.Snapshot(before: aboutBefore, after: entries, pendingID: pendingID,
                                                  reviewsBefore: reviewsBefore, reviewsAfter: reviewsAfter)
            value.entries = entries
            try saveConsolidation(value, original: original, reviews: reviewChanged ? after : nil)
            return (about, added, merged, pendingID)
        }
    }

    private func saveConsolidation(_ value: AboutMemory, original: AboutMemory, reviews: [ReviewCard]?) throws {
        try saveAbout(value)
        guard let reviews else { return }
        do {
            try saveStructured(reviews, lane: .review, documents: reviews.map { $0.document(in: .review) })
        } catch {
            try saveAbout(original)
            throw error
        }
    }

    private func restoring<E: StructuredEntry & Equatable>(
        _ before: [E], after: [E], current: [E], preservingChanges: Bool = false
    ) throws -> [E] {
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var currentByID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in Set(beforeByID.keys).union(afterByID.keys) where beforeByID[id] != afterByID[id] {
            guard currentByID[id] == afterByID[id] else {
                if preservingChanges { continue }
                throw MemoryStoreError.versionConflict
            }
            currentByID[id] = beforeByID[id]
        }
        return (before.map(\.id) + current.map(\.id)).compactMap { currentByID.removeValue(forKey: $0) }
    }

    private func makeReviewCard(_ draft: ReviewCardDraft, at date: Date) throws -> ReviewCard {
        let text = ([draft.topic, draft.question, draft.answer] + (draft.aliases ?? [])).joined(separator: "\n")
        let secretPattern = #"(?i)(bearer\s+[A-Za-z0-9_.-]{8,}|sk-[A-Za-z0-9_-]{12,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:api[_ -]?key|password|密码|密钥)\s*[:：=]\s*\S{4,})"#
        guard text.range(of: secretPattern, options: .regularExpression) == nil else {
            throw MemoryStoreError.invalidText
        }
        let aliases = cleanAliases(draft.aliases ?? [])
        return ReviewCard(topic: try checkedText(draft.topic, limit: 512),
                          question: try checkedText(draft.question), answer: try checkedText(draft.answer),
                          nextReviewAt: try reviewDate(after: 1, from: date),
                          aliases: aliases.isEmpty ? nil : aliases)
    }

    private func cleanAliases(_ names: [String]) -> [String] {
        var seen = Set<String>()
        let valid = names.compactMap { try? checkedText($0, limit: 120) }
        return Array(valid.filter { seen.insert(normalized($0)).inserted }.prefix(12))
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
