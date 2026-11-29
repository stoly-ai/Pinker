import XCTest
@testable import PixelPet

final class TokenizerAndRecallGoldenTests: XCTestCase {
    func testBigramSplitsCompoundsAndKeepsLatin() {
        let columns = ChineseTokenizer.columns(for: "像素桌宠 AirPods切HFP")
        XCTAssertEqual(columns.bigrams, ["像素", "素桌", "桌宠", "airpods", "切", "hfp"])
        XCTAssertEqual(ChineseTokenizer.columns(for: "宠").bigrams, ["宠"])
    }

    func testMatchExpressionQuotesOperators() throws {
        let expression = ChineseTokenizer.matchExpression(for: "NOT OR AND NEAR \"桌宠\" * - ( )")
        let text = try XCTUnwrap(expression)
        XCTAssertTrue(text.contains("\"not\""))
        XCTAssertTrue(text.contains("\"or\""))
        XCTAssertTrue(text.contains("\"and\""))
        XCTAssertTrue(text.contains("\"near\""))
        XCTAssertFalse(text.contains("*"))
        XCTAssertFalse(text.contains("-"))
        XCTAssertTrue(text.contains(" OR tokenized_bigram : ("))
        XCTAssertNil(ChineseTokenizer.matchExpression(for: "***\"'()"))
    }

    func testDecayStaysBounded() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let ancient = now.addingTimeInterval(-86_400 * 10_000)
        let session = MemoryRanking.decay(
            kind: .sessionTurn,
            path: "sessions/a.md",
            createdAt: ancient,
            now: now
        )
        XCTAssertGreaterThan(session, 0)
        XCTAssertLessThan(session, 1)
        XCTAssertTrue(session.isFinite)
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memory/preferences/a.md", createdAt: ancient, now: now),
            1
        )
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memory/life/a.md", createdAt: ancient, now: now),
            1
        )
        XCTAssertEqual(MemoryRanking.decay(kind: .note, path: "notes/a.md", createdAt: ancient, now: now), 1)
        XCTAssertEqual(MemoryRanking.decay(kind: .journal, path: "journal/a.md", createdAt: ancient, now: now), 1)
        XCTAssertLessThan(
            MemoryRanking.decay(kind: .memory, path: "memory/plans/a.md", createdAt: ancient, now: now),
            1
        )
        let aged = now.addingTimeInterval(-180 * 86_400)
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memories/preferences/plans/a.md", createdAt: aged, now: now),
            1
        )
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memories/life/thoughts/a.md", createdAt: aged, now: now),
            1
        )
        let expectedPlan = 1.0 / 7.0
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memories/plans/a.md", createdAt: aged, now: now),
            expectedPlan,
            accuracy: 0.001
        )
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memory/plans/a.md", createdAt: aged, now: now),
            expectedPlan,
            accuracy: 0.001
        )
        XCTAssertEqual(
            MemoryRanking.decay(kind: .memory, path: "memories/thoughts/a.md", createdAt: aged, now: now),
            expectedPlan,
            accuracy: 0.001
        )
        let future = MemoryRanking.decay(
            kind: .sessionTurn,
            path: "sessions/a.md",
            createdAt: now.addingTimeInterval(86_400),
            now: now
        )
        XCTAssertEqual(future, 1)
        XCTAssertEqual(
            MemoryRanking.decay(
                kind: .sessionTurn,
                path: "sessions/a.md",
                createdAt: Date(timeIntervalSince1970: -10),
                now: now
            ),
            1
        )
        XCTAssertEqual(
            MemoryRanking.decay(
                kind: .sessionTurn,
                path: "sessions/a.md",
                createdAt: Date(timeIntervalSince1970: 5_000_000_000),
                now: now
            ),
            1
        )
        XCTAssertFalse(MemoryRanking.isUsable(Date(timeIntervalSince1970: -1)))
        XCTAssertFalse(MemoryRanking.isUsable(Date(timeIntervalSince1970: 5_000_000_000)))
    }

    func testWeightOrderAndBm25Direction() throws {
        let db = try MemoryIndexDB.inMemory()
        let now = GoldenClock.now
        try insert(db, id: "note", kind: .note, path: "notes/w.md", content: "weighttoken 权重探针", at: now)
        try insert(db, id: "memory", kind: .memory, path: "memory/preferences/w.md", content: "weighttoken 权重探针", at: now)
        try insert(db, id: "journal", kind: .journal, path: "journal/w.md", content: "weighttoken 权重探针", at: now)
        try insert(db, id: "turn", kind: .sessionTurn, path: "sessions/w.md", content: "weighttoken 权重探针", at: now)
        try insert(db, id: "filler", kind: .memory, path: "memory/life/f.md", content: "另一篇完全无关的填充", at: now)
        let hits = try db.search("weighttoken", limit: 10, now: now)
        XCTAssertEqual(hits.map(\.documentID), ["note", "memory", "journal", "turn"])
        XCTAssertTrue(hits.allSatisfy { $0.score > 0 })
        XCTAssertEqual(hits[0].score / hits[1].score, 2.0 / 1.2, accuracy: 0.01)
        XCTAssertEqual(hits[1].score / hits[3].score, 1.2 / 0.6, accuracy: 0.01)
        XCTAssertEqual(hits[2].score / hits[3].score, 1.0 / 0.6, accuracy: 0.01)

        try insert(db, id: "short", kind: .memory, path: "memory/life/short.md", content: "ranktoken", at: now)
        try insert(
            db,
            id: "long",
            kind: .memory,
            path: "memory/life/long.md",
            content: "ranktoken " + String(repeating: "填充内容", count: 30),
            at: now
        )
        let ranked = try db.search("ranktoken", limit: 2, now: now)
        XCTAssertEqual(ranked.map(\.documentID), ["short", "long"])
        XCTAssertGreaterThan(ranked[0].score, ranked[1].score)
    }

    func testOldPreferenceOutranksOldPlan() throws {
        let db = try MemoryIndexDB.inMemory()
        let now = GoldenClock.now
        let old = now.addingTimeInterval(-180 * 86_400)
        try insert(db, id: "pref", kind: .memory, path: "memory/preferences/p.md", content: "decaytoken 衰减探针", at: old)
        try insert(db, id: "life", kind: .memory, path: "memory/life/l.md", content: "decaytoken 衰减探针", at: old)
        try insert(db, id: "plan", kind: .memory, path: "memory/plans/p.md", content: "decaytoken 衰减探针", at: old)
        try insert(db, id: "thought", kind: .memory, path: "memory/thoughts/t.md", content: "decaytoken 衰减探针", at: old)
        try insert(db, id: "note", kind: .note, path: "notes/n.md", content: "decaytoken 衰减探针", at: old)
        try insert(db, id: "turn", kind: .sessionTurn, path: "sessions/t.md", content: "decaytoken 衰减探针", at: old)
        try insert(db, id: "fresh-plan", kind: .memory, path: "memory/plans/fresh.md", content: "decaytoken 衰减探针", at: now)
        try insert(db, id: "filler", kind: .journal, path: "journal/f.md", content: "无关日记", at: now)
        let hits = try db.search("decaytoken", limit: 10, now: now)
        let score = Dictionary(uniqueKeysWithValues: hits.map { ($0.documentID, $0.score) })
        XCTAssertEqual(score["pref"]!, score["life"]!, accuracy: 1e-9)
        XCTAssertGreaterThan(score["pref"]!, score["plan"]!)
        XCTAssertEqual(score["plan"]! / score["pref"]!, 1.0 / 7.0, accuracy: 0.02)
        XCTAssertEqual(score["thought"]!, score["plan"]!, accuracy: 1e-9)
        XCTAssertEqual(score["note"]! / score["pref"]!, 2.0 / 1.2, accuracy: 0.02)
        XCTAssertGreaterThan(score["fresh-plan"]!, score["plan"]!)
        XCTAssertGreaterThan(score["fresh-plan"]!, score["turn"]!)
        XCTAssertTrue(hits.allSatisfy { $0.score.isFinite && $0.score > 0 })
    }

    func testInvalidDocumentsAreExcluded() throws {
        let db = try loadedGoldenIndex()
        let hits = try db.search("深色主题", limit: 5, now: GoldenClock.now)
        XCTAssertEqual(hits.map(\.documentID), ["pref-dark"])
        XCTAssertTrue(hits.allSatisfy { $0.invalidAt == nil })
    }

    func testExternalContentSyncAndRebuild() throws {
        let db = try MemoryIndexDB.inMemory()
        let now = GoldenClock.now
        try insert(db, id: "doc", kind: .note, path: "notes/doc.md", content: "初始词 alphaone", at: now, tags: ["独有标签zxcv"])
        XCTAssertEqual(try db.search("alphaone", limit: 3, now: now).map(\.documentID), ["doc"])
        XCTAssertEqual(try db.search("独有标签zxcv", limit: 3, now: now).map(\.documentID), ["doc"])

        try db.upsert(document(id: "doc", kind: .note, path: "notes/doc.md", content: "换成 betatwo", at: now))
        XCTAssertTrue(try db.search("alphaone", limit: 3, now: now).isEmpty)
        XCTAssertEqual(try db.search("betatwo", limit: 3, now: now).map(\.documentID), ["doc"])

        try db.replaceContentAndTokensForTesting(
            id: "doc",
            content: "应该找回 gammatree",
            naturalLanguage: "staletoken",
            bigram: "staletoken"
        )
        XCTAssertEqual(try db.search("staletoken", limit: 3, now: now).map(\.documentID), ["doc"])
        try db.rebuild()
        XCTAssertTrue(try db.search("staletoken", limit: 3, now: now).isEmpty)
        XCTAssertEqual(try db.search("gammatree", limit: 3, now: now).map(\.documentID), ["doc"])
        XCTAssertEqual(try db.tokenizerVersion(), ChineseTokenizer.version)

        let schema = try db.virtualTableSQL().lowercased()
        XCTAssertTrue(schema.contains("content="))
        XCTAssertTrue(schema.contains("documents"))
        XCTAssertTrue(schema.contains("tokenized_nl"))
        XCTAssertTrue(schema.contains("tokenized_bigram"))
        XCTAssertFalse(schema.contains("content_raw"))

        try db.delete(id: "doc")
        XCTAssertTrue(try db.search("gammatree", limit: 3, now: now).isEmpty)
        XCTAssertEqual(try db.documentCount(), 0)
    }

    func testSpecialCharacterQueriesDoNotThrow() throws {
        let db = try MemoryIndexDB.inMemory()
        try insert(
            db,
            id: "pet",
            kind: .memory,
            path: "memory/life/pet.md",
            content: "像素桌宠会在屏幕边缘",
            at: GoldenClock.now
        )
        let nasty = ["NOT OR AND NEAR(2) \"桌宠\" * -宠 (摸鱼) '自签名' : ^", "***", "\"\"", "'); DROP TABLE documents; --"]
        for query in nasty {
            XCTAssertNoThrow(try db.search(query, limit: 5, now: GoldenClock.now))
        }
        XCTAssertEqual(try db.documentCount(), 1)
        XCTAssertEqual(try db.search("桌宠", limit: 1, now: GoldenClock.now).map(\.documentID), ["pet"])
        XCTAssertNoThrow(try db.search(String(repeating: "词", count: 80), limit: 5, now: GoldenClock.now))
        let long = (1...40).map { "token\($0)" }.joined(separator: " ")
        let expression = try XCTUnwrap(ChineseTokenizer.matchExpression(for: long))
        XCTAssertLessThan(expression.count, 1_200)
        XCTAssertNoThrow(try db.search(long, limit: 5, now: Date(timeIntervalSince1970: -1)))
    }

    func testTagOnlyQueryReturnsTheDocument() throws {
        let db = try MemoryIndexDB.inMemory()
        try insert(
            db,
            id: "tagged",
            kind: .note,
            path: "notes/tagged.md",
            content: "正文里没有那个标记",
            at: GoldenClock.now,
            tags: ["星标归档"]
        )
        let hits = try db.search("星标归档", limit: 3, now: GoldenClock.now)
        XCTAssertEqual(hits.map(\.documentID), ["tagged"])
        XCTAssertEqual(hits.first?.matchedColumns, [])
    }

    func testReopenRebuildsWhenTokenizerVersionIsMissingOrStale() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pixelpet-t04-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try expectReindexOnReopen(root.appendingPathComponent("missing.sqlite"), version: nil)
        try expectReindexOnReopen(root.appendingPathComponent("stale.sqlite"), version: "nl-word+cjk-bigram-v0")
    }

    func testFenPingIsBigramOnly() throws {
        let db = try MemoryIndexDB.inMemory()
        try insert(
            db,
            id: "r-split",
            kind: .memory,
            path: "memory/plans/r-split.md",
            content: "写代码时我要分屏，左边预览右边编辑器",
            at: GoldenClock.now
        )
        let dual = try db.search("分屏", limit: 3, now: GoldenClock.now)
        let naturalLanguage = try db.search("分屏", limit: 3, now: GoldenClock.now, scope: .naturalLanguageOnly)
        XCTAssertEqual(dual.map(\.documentID), ["r-split"])
        XCTAssertEqual(dual.first?.matchedColumns, [.bigram])
        XCTAssertTrue(naturalLanguage.isEmpty)
    }

    func testGoldenRecallMetrics() throws {
        let db = try loadedGoldenIndex()
        XCTAssertGreaterThanOrEqual(GoldenCorpus.queries.count, 60)
        XCTAssertLessThanOrEqual(GoldenCorpus.queries.count, 80)
        let started = Date()
        let dual = try metrics(db, scope: .dual)
        let naturalLanguage = try metrics(db, scope: .naturalLanguageOnly)
        let elapsed = Date().timeIntervalSince(started)
        let report = """
        T04_METRIC queries=\(GoldenCorpus.queries.count) documents=\(GoldenCorpus.documents.count)
        T04_METRIC dual R@1=\(dual.recallAt1) R@3=\(dual.recallAt3) R@5=\(dual.recallAt5) MRR=\(dual.mrr)
        T04_METRIC nl R@1=\(naturalLanguage.recallAt1) R@3=\(naturalLanguage.recallAt3) R@5=\(naturalLanguage.recallAt5) MRR=\(naturalLanguage.mrr)
        T04_METRIC elapsed_ms=\(elapsed * 1000)
        T04_METRIC dual_misses=\(dual.misses.joined(separator: "|"))
        T04_METRIC nl_misses=\(naturalLanguage.misses.joined(separator: "|"))
        """
        print(report)
        XCTAssertEqual(dual.recallAt1, 1.0, accuracy: 0.001, report)
        XCTAssertEqual(dual.recallAt3, 1.0, accuracy: 0.001)
        XCTAssertEqual(dual.recallAt5, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(dual.recallAt1, naturalLanguage.recallAt1)
        XCTAssertGreaterThan(dual.mrr, naturalLanguage.mrr)
        XCTAssertLessThan(elapsed, 5)
    }

    private func expectReindexOnReopen(_ url: URL, version: String?) throws {
        do {
            let seeded = try MemoryIndexDB.onDisk(at: url)
            try insert(
                seeded,
                id: "doc",
                kind: .note,
                path: "notes/doc.md",
                content: "应该找回 freshword",
                at: GoldenClock.now
            )
            try seeded.replaceContentAndTokensForTesting(
                id: "doc",
                content: "应该找回 freshword",
                naturalLanguage: "staletoken",
                bigram: "staletoken"
            )
            try seeded.setTokenizerVersionForTesting(version)
            XCTAssertEqual(try seeded.search("staletoken", limit: 3, now: GoldenClock.now).map(\.documentID), ["doc"])
        }

        let reopened = try MemoryIndexDB.onDisk(at: url)
        XCTAssertTrue(try reopened.search("staletoken", limit: 3, now: GoldenClock.now).isEmpty)
        XCTAssertEqual(try reopened.search("freshword", limit: 3, now: GoldenClock.now).map(\.documentID), ["doc"])
        XCTAssertEqual(try reopened.tokenizerVersion(), ChineseTokenizer.version)
    }

    private func loadedGoldenIndex() throws -> MemoryIndexDB {
        let db = try MemoryIndexDB.inMemory()
        for item in GoldenCorpus.documents {
            let created = GoldenClock.now.addingTimeInterval(-item.ageDays * 86_400)
            try db.upsert(
                document(
                    id: item.id,
                    kind: item.kind,
                    path: item.path,
                    content: item.content,
                    at: created,
                    messageID: item.messageID,
                    invalidAt: item.invalidated ? created : nil
                )
            )
        }
        return db
    }

    private func metrics(
        _ db: MemoryIndexDB,
        scope: ChineseTokenizer.ColumnScope
    ) throws -> RecallMetrics {
        var reciprocal = 0.0
        var at1 = 0
        var at3 = 0
        var at5 = 0
        var misses: [String] = []
        for item in GoldenCorpus.queries {
            let hits = try db.search(item.query, limit: 5, now: GoldenClock.now, scope: scope)
            if let rank = hits.firstIndex(where: { $0.documentID == item.expectedID }).map({ $0 + 1 }) {
                reciprocal += 1 / Double(rank)
                if rank <= 1 { at1 += 1 }
                if rank <= 3 { at3 += 1 }
                if rank <= 5 { at5 += 1 }
            } else {
                misses.append(item.query)
            }
        }
        let count = Double(GoldenCorpus.queries.count)
        return RecallMetrics(
            recallAt1: Double(at1) / count,
            recallAt3: Double(at3) / count,
            recallAt5: Double(at5) / count,
            mrr: reciprocal / count,
            misses: misses
        )
    }

    private func insert(
        _ db: MemoryIndexDB,
        id: String,
        kind: MemoryKind,
        path: String,
        content: String,
        at date: Date,
        tags: [String] = [],
        messageID: String? = nil,
        invalidAt: Date? = nil
    ) throws {
        try db.upsert(
            document(
                id: id,
                kind: kind,
                path: path,
                content: content,
                at: date,
                tags: tags,
                messageID: messageID,
                invalidAt: invalidAt
            )
        )
    }

    private func document(
        id: String,
        kind: MemoryKind,
        path: String,
        content: String,
        at date: Date,
        tags: [String] = [],
        messageID: String? = nil,
        invalidAt: Date? = nil
    ) -> MemoryDocument {
        MemoryDocument(
            id: id,
            path: path,
            kind: kind,
            messageID: messageID,
            title: "",
            abstract: "",
            content: content,
            tags: tags,
            createdAt: date,
            updatedAt: date,
            invalidAt: invalidAt
        )
    }
}

private struct RecallMetrics {
    var recallAt1: Double
    var recallAt3: Double
    var recallAt5: Double
    var mrr: Double
    var misses: [String]
}
