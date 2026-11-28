import CryptoKit
import Foundation
import GRDB

/// 文档打分。`bm25()` 本身是负数，调用方必须先取反。
///
/// 衰减用 `1 / (1 + 天数 / 30)`：随时间下降，但始终落在 (0, 1]，不会变成 0、负数或 NaN。
/// `note`、`journal`、`preference`、`life` 不衰减。`plan`、`thought`、`session_turn` 衰减。
enum MemoryRanking {
    static let halfLifeDays = 30.0

    static func weight(for kind: MemoryKind) -> Double {
        switch kind {
        case .note: return 2.0
        case .memory: return 1.2
        case .journal: return 1.0
        case .sessionTurn: return 0.6
        }
    }

    static func decay(kind: MemoryKind, path: String, createdAt: Date, now: Date) -> Double {
        guard decays(kind: kind, path: path) else { return 1 }
        let ageDays = now.timeIntervalSince(createdAt) / 86_400
        let clamped = ageDays.isFinite ? max(0, ageDays) : 0
        let value = 1 / (1 + clamped / halfLifeDays)
        guard value.isFinite, value > 0 else { return 1 }
        return min(value, 1)
    }

    static func decays(kind: MemoryKind, path: String) -> Bool {
        switch kind {
        case .note, .journal:
            return false
        case .sessionTurn:
            return true
        case .memory:
            guard let category = memoryCategory(path: path) else { return false }
            return category == "plans" || category == "thoughts"
        }
    }

    /// 只看 `memory` 或 `memories` 根目录后面的第一级目录。
    /// `preferences/plans` 这种子目录不能把永久记忆改成会衰减的计划。
    static func memoryCategory(path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let root = parts.firstIndex(where: { $0 == "memory" || $0 == "memories" }),
              parts.index(after: root) < parts.endIndex else {
            return nil
        }
        return parts[parts.index(after: root)]
    }

    static let decayFunction = DatabaseFunction(
        "pp_decay",
        argumentCount: 4,
        pure: true
    ) { values -> Double in
        guard values.count == 4,
              let kindRaw = String.fromDatabaseValue(values[0]),
              let path = String.fromDatabaseValue(values[1]),
              let createdAt = Date.fromDatabaseValue(values[2]),
              let now = Date.fromDatabaseValue(values[3]),
              let kind = MemoryKind(rawValue: kindRaw) else {
            return 1
        }
        return decay(kind: kind, path: path, createdAt: createdAt, now: now)
    }
}

struct MemoryDocument: Equatable, Sendable {
    var id: String
    var path: String
    var kind: MemoryKind
    var messageID: String?
    var title: String
    var abstract: String
    var content: String
    var tags: [String]
    var createdAt: Date
    var updatedAt: Date
    var invalidAt: Date?

    init(
        id: String,
        path: String,
        kind: MemoryKind,
        messageID: String? = nil,
        title: String = "",
        abstract: String = "",
        content: String,
        tags: [String] = [],
        createdAt: Date,
        updatedAt: Date,
        invalidAt: Date? = nil
    ) {
        self.id = id
        self.path = path
        self.kind = kind
        self.messageID = messageID
        self.title = title
        self.abstract = abstract
        self.content = content
        self.tags = tags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.invalidAt = invalidAt
    }
}

/// GRDB 外部内容 FTS5 索引。正文只存在 `documents.content_raw`。
///
/// 不使用「FTS 自己再存一份正文」。派生的分词列必须放在 `documents` 上：
/// GRDB 的 `synchronize(withTable:)` 只会同步同名列，`rebuild` 也从这些列读取。
/// 列对不上时，触发器会把空值写进索引，全量重建会直接失败。
final class MemoryIndexDB: Sendable {
    static let tokenizerVersionKey = "tokenizer_version"

    private let queue: DatabaseQueue

    private init(queue: DatabaseQueue) throws {
        self.queue = queue
        try queue.write { db in
            try Self.migrate(db)
            let stored = try String.fetchOne(
                db,
                sql: "SELECT value FROM meta WHERE key = ?",
                arguments: [Self.tokenizerVersionKey]
            )
            if stored == nil || stored != ChineseTokenizer.version {
                try Self.reindex(db)
            }
        }
    }

    static func inMemory() throws -> MemoryIndexDB {
        try MemoryIndexDB(queue: DatabaseQueue(configuration: configuration()))
    }

    static func onDisk(at url: URL) throws -> MemoryIndexDB {
        try MemoryIndexDB(queue: DatabaseQueue(path: url.path, configuration: configuration()))
    }

    func upsert(_ document: MemoryDocument) throws {
        try queue.write { db in
            let tokens = Self.tokens(for: document)
            if var existing = try DocumentRow.filter(Column("id") == document.id).fetchOne(db) {
                existing.apply(document, tokens: tokens)
                try existing.update(db)
            } else {
                let row = DocumentRow(document: document, tokens: tokens)
                try row.insert(db)
            }
        }
    }

    func delete(id: String) throws {
        try queue.write { db in
            try db.execute(sql: "DELETE FROM documents WHERE id = ?", arguments: [id])
        }
    }

    /// 用当前分词器重写派生列，再让 FTS5 从外部内容表重建。正文不会多存一份。
    func rebuild() throws {
        try queue.write { db in
            try Self.reindex(db)
        }
    }

    func tokenizerVersion() throws -> String {
        try queue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM meta WHERE key = ?",
                arguments: [Self.tokenizerVersionKey]
            ) ?? ""
        }
    }

    /// 测试用：把派生分词改成过期值，确认触发器先跟着走，再由 `rebuild()` 从正文重切。
    func replaceContentAndTokensForTesting(
        id: String,
        content: String,
        naturalLanguage: String,
        bigram: String
    ) throws {
        try queue.write { db in
            try db.execute(
                sql: """
                UPDATE documents
                SET content_raw = ?, tokenized_nl = ?, tokenized_bigram = ?
                WHERE id = ?
                """,
                arguments: [content, naturalLanguage, bigram, id]
            )
        }
    }

    /// 测试用：删掉或改写版本号，下一回打开同一个库时应按正文重建。
    func setTokenizerVersionForTesting(_ version: String?) throws {
        try queue.write { db in
            if let version {
                try db.execute(
                    sql: """
                    INSERT INTO meta(key, value) VALUES(?, ?)
                    ON CONFLICT(key) DO UPDATE SET value = excluded.value
                    """,
                    arguments: [Self.tokenizerVersionKey, version]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM meta WHERE key = ?",
                    arguments: [Self.tokenizerVersionKey]
                )
            }
        }
    }

    func documentCount() throws -> Int {
        try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM documents") ?? 0
        }
    }

    func virtualTableSQL() throws -> String {
        try queue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE name = 'documents_fts'"
            ) ?? ""
        }
    }

    func search(
        _ query: String,
        limit: Int,
        now: Date = Date(),
        scope: ChineseTokenizer.ColumnScope = .dual
    ) throws -> [MemorySearchHit] {
        guard limit > 0, let match = ChineseTokenizer.matchExpression(for: query, scope: scope) else {
            return []
        }
        return try queue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT
                    d.id AS id,
                    d.kind AS kind,
                    d.path AS path,
                    d.message_id AS message_id,
                    d.title AS title,
                    d.content_raw AS content_raw,
                    (-bm25(documents_fts)) * d.weight * pp_decay(d.kind, d.path, d.created_at, ?) AS score,
                    bm25(documents_fts, 1.0, 0.0, 0.0) AS nl_bm25,
                    bm25(documents_fts, 0.0, 1.0, 0.0) AS bi_bm25
                FROM documents_fts
                JOIN documents d ON d.rowid = documents_fts.rowid
                WHERE documents_fts MATCH ?
                  AND d.invalid_at IS NULL
                ORDER BY score DESC, d.id ASC
                LIMIT ?
                """,
                arguments: [now.timeIntervalSince1970, match, limit]
            )
            return rows.compactMap { Self.hit(from: $0, query: query) }
        }
    }

    private static func configuration() -> Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.add(function: MemoryRanking.decayFunction)
        }
        configuration.label = "MemoryIndexDB"
        return configuration
    }

    private static func migrate(_ db: Database) throws {
        try db.create(table: "documents", ifNotExists: true) { table in
            table.autoIncrementedPrimaryKey("rowid")
            table.column("id", .text).notNull().unique()
            table.column("path", .text).notNull()
            table.column("kind", .text).notNull()
            table.column("message_id", .text)
            table.column("title", .text).notNull()
            table.column("abstract", .text).notNull()
            table.column("content_raw", .text).notNull()
            table.column("weight", .double).notNull()
            table.column("created_at", .datetime).notNull()
            table.column("updated_at", .datetime).notNull()
            table.column("invalid_at", .datetime)
            table.column("content_hash", .text).notNull()
            table.column("tokenized_nl", .text).notNull()
            table.column("tokenized_bigram", .text).notNull()
            table.column("tags", .text).notNull().defaults(to: "")
        }
        try db.create(table: "meta", ifNotExists: true) { table in
            table.primaryKey("key", .text)
            table.column("value", .text).notNull()
        }
        let ftsExists = try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'documents_fts')"
        ) ?? false
        if !ftsExists {
            try db.create(virtualTable: "documents_fts", using: FTS5()) { table in
                table.synchronize(withTable: "documents")
                table.column("tokenized_nl")
                table.column("tokenized_bigram")
                table.column("tags")
            }
        }
    }

    private static func reindex(_ db: Database) throws {
        let rows = try DocumentRow.fetchAll(db)
        for var row in rows {
            let columns = ChineseTokenizer.columns(for: row.indexedText)
            row.tokenizedNL = columns.naturalLanguageText
            row.tokenizedBigram = columns.bigramText
            try row.update(db)
        }
        try db.execute(sql: "INSERT INTO documents_fts(documents_fts) VALUES('rebuild')")
        try db.execute(
            sql: """
            INSERT INTO meta(key, value) VALUES(?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """,
            arguments: [tokenizerVersionKey, ChineseTokenizer.version]
        )
    }

    private static func tokens(for document: MemoryDocument) -> ChineseTokenizer.Columns {
        ChineseTokenizer.columns(for: indexedText(for: document))
    }

    private static func indexedText(for document: MemoryDocument) -> String {
        [document.title, document.abstract, document.content]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func hit(from row: Row, query: String) -> MemorySearchHit? {
        guard let id: String = row["id"],
              let kindRaw: String = row["kind"],
              let kind = MemoryKind(rawValue: kindRaw),
              let path: String = row["path"],
              let title: String = row["title"],
              let content: String = row["content_raw"],
              let score: Double = row["score"],
              let naturalLanguageBM25: Double = row["nl_bm25"],
              let bigramBM25: Double = row["bi_bm25"] else {
            return nil
        }
        var matched = Set<MemorySearchColumn>()
        if naturalLanguageBM25 < 0 {
            matched.insert(.naturalLanguage)
        }
        if bigramBM25 < 0 {
            matched.insert(.bigram)
        }
        let messageID: String? = row["message_id"]
        return MemorySearchHit(
            documentID: id,
            kind: kind,
            relativePath: path,
            messageID: messageID,
            title: title,
            excerpt: excerpt(from: content, query: query),
            matchedColumns: matched,
            score: score,
            invalidAt: nil
        )
    }

    private static func excerpt(from content: String, query: String) -> String {
        let flat = content.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let limit = 80
        guard flat.count > limit else { return flat }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.count >= 2, let range = flat.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
            let start = flat.index(range.lowerBound, offsetBy: -20, limitedBy: flat.startIndex) ?? flat.startIndex
            let end = flat.index(range.upperBound, offsetBy: 20, limitedBy: flat.endIndex) ?? flat.endIndex
            var slice = String(flat[start..<end])
            if start != flat.startIndex { slice = "…" + slice }
            if end != flat.endIndex { slice += "…" }
            return slice
        }
        return String(flat.prefix(limit)) + "…"
    }
}

private struct DocumentRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "documents"

    var rowid: Int64?
    var id: String
    var path: String
    var kind: String
    var messageID: String?
    var title: String
    var summary: String
    var contentRaw: String
    var weight: Double
    var createdAt: Date
    var updatedAt: Date
    var invalidAt: Date?
    var contentHash: String
    var tokenizedNL: String
    var tokenizedBigram: String
    var tags: String

    enum CodingKeys: String, CodingKey {
        case rowid
        case id
        case path
        case kind
        case messageID = "message_id"
        case title
        case summary = "abstract"
        case contentRaw = "content_raw"
        case weight
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case invalidAt = "invalid_at"
        case contentHash = "content_hash"
        case tokenizedNL = "tokenized_nl"
        case tokenizedBigram = "tokenized_bigram"
        case tags
    }

    var indexedText: String {
        [title, summary, contentRaw].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    init(document: MemoryDocument, tokens: ChineseTokenizer.Columns) {
        rowid = nil
        id = document.id
        path = document.path
        kind = document.kind.rawValue
        messageID = document.messageID
        title = document.title
        summary = document.abstract
        contentRaw = document.content
        weight = MemoryRanking.weight(for: document.kind)
        createdAt = document.createdAt
        updatedAt = document.updatedAt
        invalidAt = document.invalidAt
        contentHash = DocumentRow.hash(document.content)
        tokenizedNL = tokens.naturalLanguageText
        tokenizedBigram = tokens.bigramText
        tags = DocumentRow.tagText(document.tags)
    }

    mutating func apply(_ document: MemoryDocument, tokens: ChineseTokenizer.Columns) {
        id = document.id
        path = document.path
        kind = document.kind.rawValue
        messageID = document.messageID
        title = document.title
        summary = document.abstract
        contentRaw = document.content
        weight = MemoryRanking.weight(for: document.kind)
        createdAt = document.createdAt
        updatedAt = document.updatedAt
        invalidAt = document.invalidAt
        contentHash = DocumentRow.hash(document.content)
        tokenizedNL = tokens.naturalLanguageText
        tokenizedBigram = tokens.bigramText
        tags = DocumentRow.tagText(document.tags)
    }

    private static func hash(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func tagText(_ tags: [String]) -> String {
        tags
            .map { ChineseTokenizer.columns(for: $0).naturalLanguageText }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
