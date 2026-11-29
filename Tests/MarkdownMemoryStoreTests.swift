import Foundation
import XCTest
@testable import PixelPet

final class MarkdownMemoryStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pixelpet-m2a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testDirectoriesStaySeparateAndPathsCannotEscape() async throws {
        let memory = root.appendingPathComponent("Memory", isDirectory: true)
        XCTAssertThrowsError(try MarkdownMemoryStore(memoryDirectory: memory, runtimeDirectory: memory))
        XCTAssertThrowsError(
            try MarkdownMemoryStore(
                memoryDirectory: memory,
                runtimeDirectory: memory.appendingPathComponent("Runtime")
            )
        )

        let store = try makeStore()
        let outside = root.appendingPathComponent("outside.md")
        try "外部机密词".write(to: outside, atomically: true, encoding: .utf8)
        let link = memory.appendingPathComponent("notes/leak.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try await store.syncExternalChange(at: link)
        try await store.syncExternalChange(at: outside)
        let hits = try await store.search("外部机密词", limit: 5)
        XCTAssertTrue(hits.isEmpty)

        let hidden = memory.appendingPathComponent("notes/.secret.md")
        try "隐藏词不应入库".write(to: hidden, atomically: true, encoding: .utf8)
        try await store.syncExternalChange(at: hidden)
        let hiddenHits = try await store.search("隐藏词不应入库", limit: 5)
        XCTAssertTrue(hiddenHits.isEmpty)
    }

    func testAtomicWriteSessionRotationContextAndSameDaySearch() async throws {
        let clock = ManualClock(date: Date(timeIntervalSince1970: 1_796_000_000))
        let store = try makeStore(now: { clock.date })
        let noteID = try await store.saveNote(MemoryNote(title: "../门禁", body: "门禁是 4821", tags: ["家"]))
        XCTAssertTrue(noteID.hasPrefix("notes/"))
        XCTAssertFalse(noteID.contains(".."))
        let notes = try FileManager.default.contentsOfDirectory(
            at: memoryURL().appendingPathComponent("notes"),
            includingPropertiesForKeys: nil
        )
        XCTAssertTrue(notes.allSatisfy { !$0.lastPathComponent.hasPrefix(".") })
        let found = try await store.search("4821", limit: 3)
        XCTAssertEqual(found.map(\.documentID), [noteID])

        let card = try await store.createQuickMemoryCard(from: "我只喝美式")
        XCTAssertTrue(card.hasPrefix("memories/thoughts/"))
        let cardHits = try await store.search("美式", limit: 3)
        XCTAssertEqual(cardHits.map(\.documentID), [card])

        let calendar = utcCalendar()
        let start = Date(timeIntervalSince1970: 1_796_000_000)
        let session = try await store.rotateSessionIfIdle(at: start, idleTimeout: 1800)
        let same = try await store.rotateSessionIfIdle(at: start.addingTimeInterval(1800), idleTimeout: 1800)
        XCTAssertEqual(same, session)
        let rotated = try await store.rotateSessionIfIdle(at: start.addingTimeInterval(1801), idleTimeout: 1800)
        XCTAssertNotEqual(rotated, session)

        for index in 0..<12 {
            let when = start.addingTimeInterval(Double(index))
            try await store.recordTurn(
                ConversationTurn(
                    sessionID: rotated,
                    user: ConversationMessage(id: "u\(index)", text: "甲\(index)", timestamp: when),
                    assistant: ConversationMessage(id: "a\(index)", text: "乙\(index)", timestamp: when.addingTimeInterval(0.001))
                )
            )
        }
        let recent = try await store.recentContext(sessionID: rotated, maxTurns: 10, maxTokens: 2500)
        XCTAssertEqual(recent.count, 10)
        XCTAssertEqual(recent.first?.user.id, "u2")
        XCTAssertEqual(recent.last?.user.id, "u11")
        XCTAssertLessThan(recent.first!.user.timestamp, recent.last!.user.timestamp)

        let tight = try await store.recentContext(sessionID: rotated, maxTurns: 10, maxTokens: 4)
        XCTAssertEqual(tight.map(\.user.id), ["u11"])

        let hugeWhen = start.addingTimeInterval(30)
        try await store.recordTurn(
            ConversationTurn(
                sessionID: rotated,
                user: ConversationMessage(id: "huge", text: String(repeating: "哈", count: 30), timestamp: hugeWhen),
                assistant: ConversationMessage(id: "huge-a", text: "啊", timestamp: hugeWhen.addingTimeInterval(0.001))
            )
        )
        let dropped = try await store.recentContext(sessionID: rotated, maxTurns: 10, maxTokens: 10)
        XCTAssertFalse(dropped.contains { $0.user.id == "huge" })

        let day = dayString(start, calendar: calendar)
        let sessionFile = memoryURL().appendingPathComponent("sessions/\(day).jsonl")
        let raw = try String(contentsOf: sessionFile, encoding: .utf8)
        XCTAssertTrue(raw.contains("\"message_id\":\"u11\""))
        XCTAssertTrue(raw.contains("\"session_id\":\"\(rotated)\""))
        let hits = try await store.search("甲11", limit: 3)
        XCTAssertEqual(hits.map(\.kind), [.sessionTurn])
        XCTAssertEqual(hits.map(\.messageID), ["u11"])
    }

    func testPinnedBlockIsPreservedByteForByte() async throws {
        let store = try makeStore()
        let pinned = "<!-- USER_PINNED_START -->\n不要改我  \n<!-- USER_PINNED_END -->"
        let original = """
        \(pinned)

        <!-- AI_SUMMARY_START -->
        旧摘要
        <!-- AI_SUMMARY_END -->
        """
        try await store.updateCoreMemoryByUser(original)
        try await store.updateCoreMemorySummaryByAI("新的摘要")
        let data = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        XCTAssertNotNil(data.range(of: Data(pinned.utf8)))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("新的摘要"))
        XCTAssertFalse(text.contains("旧摘要"))

        let broken = "<!-- USER_PINNED_START -->\n只有开头\n"
        try await store.updateCoreMemoryByUser(broken)
        let before = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        do {
            try await store.updateCoreMemorySummaryByAI("不该写进去")
            XCTFail("锁定区不完整时必须拒绝")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .pinnedBlockInvalid)
        }
        let after = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        XCTAssertEqual(before, after)

        do {
            try await store.updateDocumentMarkdown(id: "MEMORY.md", markdown: "改掉")
            XCTFail("普通接口不能改核心印象")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .coreMemoryIsRestricted)
        }
    }

    func testExternalSyncRebuildClearProposalsAndRollback() async throws {
        let store = try makeStore()
        let note = memoryURL().appendingPathComponent("notes/external.md")
        try "外部星标词".write(to: note, atomically: true, encoding: .utf8)
        try await store.syncExternalChange(at: note)
        let created = try await store.search("外部星标词", limit: 3)
        XCTAssertEqual(created.map(\.relativePath), ["notes/external.md"])

        try "换成新外部词".write(to: note, atomically: true, encoding: .utf8)
        try await store.syncExternalChange(at: note)
        let stale = try await store.search("外部星标词", limit: 3)
        let updated = try await store.search("新外部词", limit: 3)
        XCTAssertTrue(stale.isEmpty)
        XCTAssertEqual(updated.count, 1)

        try FileManager.default.removeItem(at: note)
        try await store.syncExternalChange(at: note)
        let removed = try await store.search("新外部词", limit: 3)
        XCTAssertTrue(removed.isEmpty)

        let added = memoryURL().appendingPathComponent("journal/2026-11-28.md")
        try "日记里的西瓜".write(to: added, atomically: true, encoding: .utf8)
        try await store.rebuildIndex()
        let journalHits = try await store.search("西瓜", limit: 3)
        XCTAssertEqual(journalHits.map(\.kind), [.journal])

        let badDay = memoryURL().appendingPathComponent("sessions/2026-02-31.jsonl")
        try #"{"message_id":"bad","session_id":"s","role":"user","text":"非法日期词","timestamp":"2026-02-31T00:00:00Z"}"#
            .write(to: badDay, atomically: true, encoding: .utf8)
        let goodDay = memoryURL().appendingPathComponent("sessions/2026-11-28.jsonl")
        let good = """
        {"message_id":"badline","session_id":"s1","role":"user","text":"坏时间戳词","timestamp":"not-a-date"}
        {"message_id":"u-good","session_id":"s1","role":"user","text":"合法会话词","timestamp":"2026-11-28T00:00:00.000Z"}
        {"message_id":"a-good","session_id":"s1","role":"assistant","text":"在的","timestamp":"2026-11-28T00:00:01.000Z"}
        """
        try good.write(to: goodDay, atomically: true, encoding: .utf8)
        try await store.rebuildIndex()
        let invalidDay = try await store.search("非法日期词", limit: 3)
        let badStamp = try await store.search("坏时间戳词", limit: 3)
        let goodTurn = try await store.search("合法会话词", limit: 3)
        XCTAssertTrue(invalidDay.isEmpty)
        XCTAssertTrue(badStamp.isEmpty)
        XCTAssertEqual(goodTurn.map(\.messageID), ["u-good"])

        let watermark = MemoryDistillationWatermark(messageID: "u-good", contentHash: "abc")
        try await store.setDistillationWatermark(watermark)
        let storedWatermark = try await store.distillationWatermark()
        XCTAssertEqual(storedWatermark, watermark)
        let proposal = try await store.submitProposal(action: .delete(targetDocumentID: "journal/2026-11-28.md"), reason: "重复了")
        XCTAssertEqual(proposal.status, .pending)
        let pending = try await store.proposals(status: .pending, limit: 10)
        XCTAssertEqual(pending.map(\.id), [proposal.id])
        let rejected = try await store.resolveProposal(id: proposal.id, decision: .reject)
        XCTAssertEqual(rejected.status, .rejected)

        let removal = try await store.submitProposal(action: .delete(targetDocumentID: "journal/2026-11-28.md"), reason: "确认删")
        let approved = try await store.resolveProposal(id: removal.id, decision: .approve)
        XCTAssertEqual(approved.status, .approved)
        let hiddenJournal = try await store.search("西瓜", limit: 3)
        XCTAssertTrue(hiddenJournal.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: added.path))
        let changes = try await store.recentAIChanges(limit: 5)
        let change = try XCTUnwrap(changes.first { $0.documentID == "journal/2026-11-28.md" })
        XCTAssertTrue(change.beforeMarkdown.contains("西瓜"))
        XCTAssertNil(change.revertedAt)
        try await store.rollbackAIChange(id: change.changeID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: added.path))
        let restored = try await store.search("西瓜", limit: 3)
        XCTAssertEqual(restored.count, 1)
        do {
            try await store.rollbackAIChange(id: change.changeID)
            XCTFail("不能回滚两次")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .alreadyReverted)
        }

        let kept = try await store.proposals(status: nil, limit: 10)
        try await store.rebuildIndex()
        let proposalsAfterRebuild = try await store.proposals(status: nil, limit: 10)
        let watermarkAfterRebuild = try await store.distillationWatermark()
        XCTAssertEqual(proposalsAfterRebuild.map(\.id), kept.map(\.id))
        XCTAssertEqual(watermarkAfterRebuild, watermark)

        try await store.clearAllMemories()
        let watermarkAfterClear = try await store.distillationWatermark()
        let proposalsAfterClear = try await store.proposals(status: nil, limit: 10)
        let journalAfterClear = try await store.search("西瓜", limit: 3)
        let turnAfterClear = try await store.search("合法会话词", limit: 3)
        XCTAssertNil(watermarkAfterClear)
        XCTAssertTrue(proposalsAfterClear.isEmpty)
        XCTAssertTrue(journalAfterClear.isEmpty)
        XCTAssertTrue(turnAfterClear.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryURL().appendingPathComponent("MEMORY.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryURL().appendingPathComponent("memories/preferences").path))
    }

    func testFSEventsPicksUpExternalEditsAndIgnoresSelfWrites() async throws {
        let store = try makeStore()
        store.startExternalChangeWatch(debounce: 0.15)
        defer { store.stopExternalChangeWatch() }
        let noteID = try await store.saveNote(MemoryNote(title: "自己写的", body: "自写词只应出现一次", tags: []))
        try await Task.sleep(nanoseconds: 400_000_000)
        let notes = try FileManager.default.contentsOfDirectory(
            at: memoryURL().appendingPathComponent("notes"),
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(notes.count, 1)
        let ownHits = try await store.search("自写词只应出现一次", limit: 3)
        XCTAssertEqual(ownHits.map(\.documentID), [noteID])

        let external = memoryURL().appendingPathComponent("notes/watched.md")
        try "监听外部词".write(to: external, atomically: true, encoding: .utf8)
        try await waitUntil(store: store, query: "监听外部词", present: true)
        try "监听改后的词".write(to: external, atomically: true, encoding: .utf8)
        try await waitUntil(store: store, query: "监听改后的词", present: true)
        let oldExternal = try await store.search("监听外部词", limit: 3)
        XCTAssertTrue(oldExternal.isEmpty)
        try FileManager.default.removeItem(at: external)
        try await waitUntil(store: store, query: "监听改后的词", present: false)
    }

    func testDeletingOneSessionTurnKeepsTheOther() async throws {
        let store = try makeStore()
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-keep", text: "保留这轮", at: when))
        try await store.recordTurn(turn(session: session, id: "u-drop", text: "删掉这轮", at: when.addingTimeInterval(1)))
        let day = dayString(when, calendar: utcCalendar())
        let proposal = try await store.submitProposal(
            action: .delete(targetDocumentID: "sessions/\(day).jsonl#u-drop"),
            reason: "只要一轮"
        )
        let approved = try await store.resolveProposal(id: proposal.id, decision: .approve)
        XCTAssertEqual(approved.status, .approved)
        let recent = try await store.recentContext(sessionID: session, maxTurns: 10, maxTokens: 2500)
        XCTAssertEqual(recent.map(\.user.id), ["u-keep"])
        let kept = try await store.search("保留这轮", limit: 3)
        let dropped = try await store.search("删掉这轮", limit: 3)
        XCTAssertEqual(kept.map(\.messageID), ["u-keep"])
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryURL().appendingPathComponent("sessions/\(day).jsonl").path))

        let core = try await store.submitProposal(action: .delete(targetDocumentID: "MEMORY.md"), reason: "不行")
        do {
            _ = try await store.resolveProposal(id: core.id, decision: .approve)
            XCTFail("不能批准删掉核心印象")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .coreMemoryIsRestricted)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryURL().appendingPathComponent("MEMORY.md").path))
    }

    func testDeletingATurnKeepsUnparsedRawBytes() async throws {
        let store = try makeStore()
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-keep", text: "保留这轮", at: when))
        try await store.recordTurn(turn(session: session, id: "u-drop", text: "删掉这轮", at: when.addingTimeInterval(1)))
        let day = dayString(when, calendar: utcCalendar())
        let file = memoryURL().appendingPathComponent("sessions/\(day).jsonl")
        let before = try Data(contentsOf: file)
        var keptPrefix = Data()
        var newlines = 0
        for byte in before {
            if newlines >= 2 { break }
            keptPrefix.append(byte)
            if byte == 0x0A { newlines += 1 }
        }
        let bad = Data("这是无法解析的原始行-KEEP-字节\n".utf8)
        var mixed = before
        mixed.append(bad)
        try mixed.write(to: file, options: .atomic)
        let proposal = try await store.submitProposal(
            action: .delete(targetDocumentID: "sessions/\(day).jsonl#u-drop"),
            reason: "只删一轮"
        )
        _ = try await store.resolveProposal(id: proposal.id, decision: .approve)
        let after = try Data(contentsOf: file)
        var expected = keptPrefix
        expected.append(bad)
        XCTAssertEqual(after, expected)
        let recent = try await store.recentContext(sessionID: session, maxTurns: 10, maxTokens: 2500)
        XCTAssertEqual(recent.map(\.user.id), ["u-keep"])
        let dropped = try await store.search("删掉这轮", limit: 3)
        XCTAssertTrue(dropped.isEmpty)
    }

    func testFirstSummaryRollbackRemovesOnlyTheNewRegion() async throws {
        let store = try makeStore()
        let original = """
        <!-- USER_PINNED_START -->
        锁定原文
        <!-- USER_PINNED_END -->
        """
        try await store.updateCoreMemoryByUser(original)
        try await store.updateCoreMemorySummaryByAI("第一次摘要")
        let changes = try await store.recentAIChanges(limit: 5)
        let change = try XCTUnwrap(changes.first { $0.documentID == "MEMORY.md" })
        try await store.rollbackAIChange(id: change.changeID)
        let rolled = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        let pinned = Data("<!-- USER_PINNED_START -->\n锁定原文\n<!-- USER_PINNED_END -->".utf8)
        XCTAssertNotNil(rolled.range(of: pinned))
        let text = try XCTUnwrap(String(data: rolled, encoding: .utf8))
        XCTAssertFalse(text.contains("AI_SUMMARY"))
        XCTAssertFalse(text.contains("第一次摘要"))
        XCTAssertEqual(text, original)
    }

    func testRollbackWithoutFingerprintRefusesToOverwrite() async throws {
        let store = try makeStore()
        let noteID = try await store.saveNote(MemoryNote(title: "旧记录", body: "原文还在", tags: []))
        let url = memoryURL().appendingPathComponent(noteID)
        let before = try Data(contentsOf: url)
        let db = try MemoryIndexDB.onDisk(at: root.appendingPathComponent("Runtime/index.sqlite"))
        try db.insertAIChange(
            StoredAIChange(
                id: "legacy-no-fingerprint",
                documentID: noteID,
                action: "update",
                beforeMarkdown: "这不该写回去",
                createdAt: Date(timeIntervalSince1970: 1_796_000_000),
                fingerprint: nil
            )
        )
        do {
            try await store.rollbackAIChange(id: "legacy-no-fingerprint")
            XCTFail("没有指纹时不能静默覆盖")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .rollbackConflict)
        }
        let after = try Data(contentsOf: url)
        XCTAssertEqual(after, before)
    }

    func testRollbackRestoresSummaryWithoutErasingNewPinnedText() async throws {
        let store = try makeStore()
        let original = """
        <!-- USER_PINNED_START -->
        最初锁定
        <!-- USER_PINNED_END -->

        <!-- AI_SUMMARY_START -->
        旧摘要
        <!-- AI_SUMMARY_END -->
        """
        try await store.updateCoreMemoryByUser(original)
        try await store.updateCoreMemorySummaryByAI("AI摘要")
        let afterAI = try String(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"), encoding: .utf8)
        try await store.updateCoreMemoryByUser(afterAI.replacingOccurrences(of: "最初锁定", with: "用户新锁定"))
        let changes = try await store.recentAIChanges(limit: 5)
        let change = try XCTUnwrap(changes.first { $0.documentID == "MEMORY.md" })
        try await store.rollbackAIChange(id: change.changeID)
        let rolled = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        let text = try XCTUnwrap(String(data: rolled, encoding: .utf8))
        let pinned = Data("<!-- USER_PINNED_START -->\n用户新锁定\n<!-- USER_PINNED_END -->".utf8)
        XCTAssertNotNil(rolled.range(of: pinned))
        XCTAssertTrue(text.contains("旧摘要"))
        XCTAssertFalse(text.contains("AI摘要"))
        XCTAssertFalse(text.contains("最初锁定"))

        try await store.updateCoreMemorySummaryByAI("第二版摘要")
        let current = try String(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"), encoding: .utf8)
        try await store.updateCoreMemoryByUser(current.replacingOccurrences(of: "第二版摘要", with: "用户又改了摘要"))
        let later = try await store.recentAIChanges(limit: 5)
        let second = try XCTUnwrap(later.first { $0.revertedAt == nil })
        let beforeConflict = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        do {
            try await store.rollbackAIChange(id: second.changeID)
            XCTFail("后来改过的摘要不能被静默盖掉")
        } catch let error as MemoryStoreError {
            XCTAssertEqual(error, .rollbackConflict)
        }
        let afterConflict = try Data(contentsOf: memoryURL().appendingPathComponent("MEMORY.md"))
        XCTAssertEqual(afterConflict, beforeConflict)
        XCTAssertTrue(String(decoding: afterConflict, as: UTF8.self).contains("用户又改了摘要"))
    }

    func testImmediateExternalEditIsNotSwallowedAsSelfWrite() async throws {
        let store = try makeStore()
        let noteID = try await store.saveNote(MemoryNote(title: "立刻改", body: "原始词AAA", tags: []))
        let url = memoryURL().appendingPathComponent(noteID)
        try "外部新词BBB".write(to: url, atomically: false, encoding: .utf8)
        try await store.syncExternalChange(at: url)
        let fresh = try await store.search("外部新词BBB", limit: 3)
        let stale = try await store.search("原始词AAA", limit: 3)
        XCTAssertEqual(fresh.map(\.documentID), [noteID])
        XCTAssertTrue(stale.isEmpty)
    }

    func testSessionSymlinkCannotEscapeTheMemoryDirectory() async throws {
        let store = try makeStore()
        let day = dayString(Date(timeIntervalSince1970: 1_796_000_000), calendar: utcCalendar())
        let outside = root.appendingPathComponent("secret.jsonl")
        let stamp = "\(day)T00:00:00.000Z"
        let secret = """
        {"message_id":"ext","session_id":"s-out","role":"user","text":"目录外机密词xyz","timestamp":"\(stamp)"}
        {"message_id":"ext-a","session_id":"s-out","role":"assistant","text":"不该看见","timestamp":"\(stamp)"}
        """
        try secret.write(to: outside, atomically: true, encoding: .utf8)
        let link = memoryURL().appendingPathComponent("sessions/\(day).jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let recent = try await store.recentContext(sessionID: "s-out", maxTurns: 10, maxTokens: 2500)
        try await store.syncExternalChange(at: link)
        try await store.rebuildIndex()
        let hits = try await store.search("目录外机密词xyz", limit: 5)
        XCTAssertTrue(recent.isEmpty)
        XCTAssertTrue(hits.isEmpty)
    }

    func testSymlinkMemoryRootIsRejected() throws {
        let real = root.appendingPathComponent("real-memory", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("linked-memory")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertThrowsError(
            try MarkdownMemoryStore(
                memoryDirectory: link,
                runtimeDirectory: root.appendingPathComponent("Runtime"),
                now: { Date(timeIntervalSince1970: 1_796_000_000) },
                calendar: utcCalendar()
            )
        ) { error in
            XCTAssertEqual(error as? MemoryStoreError, .pathEscape)
        }
    }

    func testRenamedRootStaysAnchoredForContextAndRebuild() async throws {
        let memory = memoryURL()
        let store = try makeStore()
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        let session = try await store.rotateSessionIfIdle(at: when, idleTimeout: 1800)
        try await store.recordTurn(turn(session: session, id: "u-anchor", text: "锚定句柄里的会话", at: when))
        _ = try await store.saveNote(MemoryNote(title: "锚定笔记", body: "锚定句柄里的笔记词", tags: []))
        let moved = root.appendingPathComponent("Memory-moved", isDirectory: true)
        try FileManager.default.moveItem(at: memory, to: moved)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        let recent = try await store.recentContext(sessionID: session, maxTurns: 10, maxTokens: 2500)
        XCTAssertEqual(recent.map(\.user.text), ["锚定句柄里的会话"])
        try await store.rebuildIndex()
        let recentAfter = try await store.recentContext(sessionID: session, maxTurns: 10, maxTokens: 2500)
        XCTAssertEqual(recentAfter.map(\.user.text), ["锚定句柄里的会话"])
        let notes = try await store.search("锚定句柄里的笔记词", limit: 3)
        let turns = try await store.search("锚定句柄里的会话", limit: 3)
        XCTAssertFalse(notes.isEmpty)
        XCTAssertEqual(turns.map(\.messageID), ["u-anchor"])
    }

    func testWatcherSurvivesConcurrentStartStopAndRelease() {
        let folder = root.appendingPathComponent("watch", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for _ in 0..<20 {
            let watcher = MemoryDirectoryWatcher()
            watcher.start(path: folder.path, debounce: 0.01) { _ in }
            watcher.stop()
        }
        let watcher = MemoryDirectoryWatcher()
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            if index.isMultiple(of: 2) {
                watcher.start(path: folder.path, debounce: 0.01) { _ in }
            } else {
                watcher.stop()
            }
        }
        watcher.stop()
    }

    func testWatcherDeinitializesWithoutExplicitStop() {
        let folder = root.appendingPathComponent("watch-release", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        weak var weakWatcher: MemoryDirectoryWatcher?
        autoreleasepool {
            let watcher = MemoryDirectoryWatcher()
            weakWatcher = watcher
            watcher.start(path: folder.path, debounce: 0.05) { _ in }
        }
        XCTAssertNil(weakWatcher)
    }

    private func turn(session: String, id: String, text: String, at date: Date) -> ConversationTurn {
        ConversationTurn(
            sessionID: session,
            user: ConversationMessage(id: id, text: text, timestamp: date),
            assistant: ConversationMessage(id: "\(id)-a", text: "好", timestamp: date.addingTimeInterval(0.001))
        )
    }

    private func waitUntil(store: MarkdownMemoryStore, query: String, present: Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let hits = try await store.search(query, limit: 3)
            if hits.isEmpty != present { return }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTFail(present ? "超时还没看到外部修改" : "超时后外部文件还在索引里")
    }

    private func makeStore(now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_796_000_000) }) throws -> MarkdownMemoryStore {
        try MarkdownMemoryStore(
            memoryDirectory: memoryURL(),
            runtimeDirectory: root.appendingPathComponent("Runtime"),
            now: now,
            calendar: utcCalendar()
        )
    }

    private func memoryURL() -> URL {
        root.appendingPathComponent("Memory", isDirectory: true)
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

private final class ManualClock: @unchecked Sendable {
    var date: Date
    init(date: Date) { self.date = date }
}
