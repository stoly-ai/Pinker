import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PixelPet

final class PetPackLoaderTests: XCTestCase {
    func testBundledBocchiLoadsLooseFramesAndDialogues() throws {
        let pack = try PetPackLoader.bundled()
        XCTAssertEqual(pack.id, "bocchi-guitar-v2")
        XCTAssertEqual(pack.name, "Bocchi 后藤ひとり")
        XCTAssertEqual(pack.frameWidth, 256)
        XCTAssertEqual(pack.frameHeight, 256)
        XCTAssertEqual(pack.looseFrames.count, 17 * 24)
        XCTAssertEqual(Set(pack.stateClips.keys), [
            "idle", "waving", "jumping", "failed", "waiting", "play_guitar", "review",
            "run_right", "run_left", "eat", "walk_left", "watch_tv", "play_phone",
            "drag", "play_game", "strumming_guitar", "strumming_guitar_2"
        ])
        XCTAssertNil(pack.stateClips["running"])
        XCTAssertEqual(pack.clips[.drag]?.loop, pack.stateClips["drag"]?.loop)
        XCTAssertEqual(pack.anchor.y, 0.88, accuracy: 0.001)
        XCTAssertTrue(pack.clip(.walk, facingRight: true).flipped)
        XCTAssertEqual(pack.stateClips["idle"]?.loop.count, 24)
        XCTAssertTrue(pack.stateClips["idle"]?.start.isEmpty == true)
        let expectedLoops: [String: (start: Int, loop: Int, end: Int)] = [
            "walk_left": (9, 9, 6),
            "run_right": (8, 9, 7),
            "run_left": (8, 9, 7),
            "drag": (5, 13, 6),
            "watch_tv": (10, 9, 5),
            "play_game": (7, 5, 12),
            "play_guitar": (4, 17, 3),
            "strumming_guitar": (2, 20, 2),
            "strumming_guitar_2": (3, 19, 2),
            "play_phone": (9, 9, 6),
            "eat": (9, 9, 6),
            "review": (4, 13, 7),
            "waiting": (5, 11, 8),
            "waving": (5, 9, 10),
            "jumping": (2, 13, 9),
            "failed": (11, 4, 9)
        ]
        for (name, parts) in expectedLoops {
            let clip = try XCTUnwrap(pack.stateClips[name], name)
            XCTAssertEqual(clip.start.count, parts.start, name)
            XCTAssertEqual(clip.loop.count, parts.loop, name)
            XCTAssertEqual(clip.end.count, parts.end, name)
            XCTAssertEqual(clip.start.count + clip.loop.count + clip.end.count, 24, name)
        }
        let walk = try XCTUnwrap(pack.stateClips["walk_left"])
        let drag = try XCTUnwrap(pack.stateClips["drag"])
        XCTAssertEqual(PetClip.playbackPrefix(from: walk, to: drag, immediate: true), [])
        XCTAssertEqual(PetClip.playbackPrefix(from: drag, to: walk, immediate: false), drag.end + walk.start)
        XCTAssertEqual(PetClip.playbackPrefix(from: walk, to: walk, immediate: false), [])
        let idle = try XCTUnwrap(pack.stateClips["idle"])
        let tv = try XCTUnwrap(pack.stateClips["watch_tv"])
        var hold = PetClipSequencer(from: idle, to: tv, immediate: false)
        XCTAssertEqual(hold.current, tv.start.first)
        var held: [Int] = []
        for _ in 0..<(tv.start.count + tv.loop.count * 3) {
            if let frame = hold.advance() { held.append(frame) }
        }
        XCTAssertEqual(Array(held.prefix(tv.start.count - 1)), Array(tv.start.dropFirst()))
        let looping = Array(held.dropFirst(tv.start.count - 1))
        XCTAssertGreaterThan(looping.count, tv.loop.count)
        XCTAssertTrue(Set(looping).isSubset(of: Set(tv.loop)), "held frames must stay in the middle loop")
        XCTAssertTrue(Set(looping).isDisjoint(with: Set(tv.end)), "outro must not play while the pose is held")
        var leave = PetClipSequencer(from: tv, to: idle, immediate: false)
        var transition: [Int] = []
        if let first = leave.current { transition.append(first) }
        for _ in 0..<tv.end.count {
            if let frame = leave.advance() { transition.append(frame) }
        }
        XCTAssertEqual(Array(transition.prefix(tv.end.count)), tv.end)
        XCTAssertEqual(PetClipPolicy.mode(for: "waiting"), .forever)
        XCTAssertEqual(PetClipPolicy.mode(for: "waving"), .once)
        XCTAssertEqual(PetClipPolicy.mode(for: "walk_left"), .untilTold)
        XCTAssertEqual(PetClipPolicy.timedLoopSeconds(for: "watch_tv"), 8)
        PetClipPolicy.sustainCompanionLoop = true
        XCTAssertNil(PetClipPolicy.timedLoopSeconds(for: "watch_tv"))
        XCTAssertEqual(PetClipPolicy.mode(for: "watch_tv"), .forever)
        XCTAssertNil(PetClipPolicy.timedLoopSeconds(for: "play_game"))
        XCTAssertNil(PetClipPolicy.timedLoopSeconds(for: "review"))
        PetClipPolicy.sustainCompanionLoop = false
        XCTAssertNil(PetClipPolicy.timedLoopSeconds(for: "waiting"))
        let game = try XCTUnwrap(pack.stateClips["play_game"])
        XCTAssertEqual(game.loop.count, 5)
        XCTAssertEqual(game.end.count, 12, "cheer and sit-up stay out of the 8–12 loop")
        let jump = try XCTUnwrap(pack.stateClips["jumping"])
        let jumpFrames = jump.start + jump.loop + jump.end
        XCTAssertEqual(jump.localFrameNumber(of: jumpFrames[6]), 7)
        XCTAssertEqual(jump.localFrameNumber(of: jumpFrames[11]), 12)
        XCTAssertEqual(BocchiLoopTable.hopFrames, [7, 8, 11, 12])
        XCTAssertEqual(BocchiLoopTable.hopLift(spriteHeight: 256), 256.0 * 2 / 5, accuracy: 0.001)
        XCTAssertEqual(BocchiLoopTable.travelBudget(running: false, screenWidth: 1440), 480)
        XCTAssertEqual(BocchiLoopTable.travelBudget(running: true, screenWidth: 1440), 960)
        var introWalk = PetClipSequencer(from: idle, to: walk, immediate: false, mode: .untilTold)
        XCTAssertFalse(introWalk.looping)
        for _ in 0..<walk.start.count { _ = introWalk.advance() }
        XCTAssertTrue(introWalk.looping)
        let wave = try XCTUnwrap(pack.stateClips["waving"])
        var once = PetClipSequencer(from: idle, to: wave, immediate: false, mode: .once)
        var oncePlayed: [Int] = []
        if let first = once.current { oncePlayed.append(first) }
        for _ in 0..<(wave.start.count + wave.loop.count + wave.end.count + 4) {
            if let frame = once.advance() { oncePlayed.append(frame) }
        }
        XCTAssertTrue(once.isFinished)
        XCTAssertEqual(Array(oncePlayed.prefix(wave.start.count)), wave.start)
        XCTAssertEqual(Array(oncePlayed.dropFirst(wave.start.count).prefix(wave.loop.count)), wave.loop)
        XCTAssertEqual(Array(oncePlayed.dropFirst(wave.start.count + wave.loop.count).prefix(wave.end.count)),
                       wave.end)
        XCTAssertEqual(Set(Array(oncePlayed.dropFirst(wave.start.count).prefix(wave.loop.count))),
                       Set(wave.loop))
        var walkSeq = PetClipSequencer(from: idle, to: walk, immediate: true, mode: .untilTold)
        XCTAssertEqual(walkSeq.current, walk.loop.first)
        XCTAssertFalse(walkSeq.isFinished)
        for _ in 0..<walk.loop.count { _ = walkSeq.advance() }
        XCTAssertFalse(walkSeq.isFinished)
        walkSeq.requestFinish()
        var closing: [Int] = []
        if let first = walkSeq.current { closing.append(first) }
        for _ in 0..<(walk.loop.count + walk.end.count) {
            if let frame = walkSeq.advance() { closing.append(frame) }
            if walkSeq.isFinished { break }
        }
        XCTAssertTrue(walkSeq.isFinished)
        XCTAssertEqual(Array(closing.suffix(walk.end.count)), walk.end)
        let directory = try XCTUnwrap(PetPackLoader.bundledDirectory())
        let book = try XCTUnwrap(DialogueCatalog.load(from: directory))
        XCTAssertGreaterThanOrEqual(book.lines[.click]?.count ?? 0, 2)
        XCTAssertGreaterThanOrEqual(book.lines[.overwork]?.count ?? 0, 2)
        XCTAssertNil(DialogueCatalog.load(from: directory.deletingLastPathComponent()))
    }

    func testDialogueCatalogRejectsSymlinkAndOversizeWithoutReadingTheWholeFile() throws {
        try inTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("dialogues.json")
            try Data(#"{"click":["你好"]}"#.utf8).write(to: file)
            let book = try XCTUnwrap(DialogueCatalog.load(from: directory))
            XCTAssertEqual(book.lines[.click], ["你好"])

            let outside = directory.appendingPathComponent("outside.json")
            try Data(#"{"click":["外面"]}"#.utf8).write(to: outside)
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
            XCTAssertNil(DialogueCatalog.load(from: directory))

            try FileManager.default.removeItem(at: file)
            try Data(repeating: 0x61, count: DialogueCatalog.maximumBytes + 8).write(to: file)
            XCTAssertNil(DialogueCatalog.load(from: directory))
        }
    }

    func testNativeFillsMissingActionsUsingFallbackChainAndIdle() throws {
        try inTemporaryDirectory { directory in
            try writeNative(directory, overrides: ["fallbacks": ["work": "media", "media": "talk"]])
            try png(width: 16, height: 8, at: directory.appendingPathComponent("atlas.png"))
            let pack = try PetPackLoader.load(directory: directory)
            XCTAssertEqual(pack.anchor, CGPoint(x: 0.25, y: 0.875))
            XCTAssertEqual(pack.clips[.work], PetClip(start: [0], loop: [1], end: [0]))
            XCTAssertEqual(pack.clips[.walk], pack.clips[.idle])
        }
    }

    func testCommunityStyleV1WebPWithImplicitFilename() throws {
        try inTemporaryDirectory { directory in
            let pet = ["id": "community-fox", "displayName": "Community Fox", "description": "Example"]
            try json(pet, at: directory.appendingPathComponent("pet.json"))
            // A lossless, original 8×9 one-color fixture. It exercises ImageIO's real WebP decoder.
            let encoded = "UklGRhgAAABXRUJQVlA4TAwAAAAvBwACAChg/4vS/wA="
            try XCTUnwrap(Data(base64Encoded: encoded)).write(to: directory.appendingPathComponent("spritesheet.webp"))
            let pack = try PetPackLoader.load(directory: directory)
            XCTAssertEqual(pack.rows, 9)
            XCTAssertEqual(pack.standardClips.count, 9)
            XCTAssertEqual(pack.standardClips[.idle]?.loop, Array(0..<6))
            XCTAssertEqual(pack.standardClips[.waving]?.loop, Array(24..<28))
            XCTAssertEqual(pack.clip(.walk, facingRight: false).clip.loop.first, 16)
            XCTAssertEqual(pack.clip(.walk, facingRight: true).clip.loop.first, 8)
        }
    }

    func testV2SlugAliasBlankRowsAndDirectionalFallback() throws {
        try inTemporaryDirectory { directory in
            try json(["slug": "v2-test", "name": "Pet Test", "spriteVersionNumber": 2],
                     at: directory.appendingPathComponent("pet.json"))
            try png(width: 32, height: 44, at: directory.appendingPathComponent("spritesheet.png")) { image in
                // One idle cell, the V2 neutral cell, and one right-running cell.
                for (column, row) in [(0, 0), (6, 0), (0, 1)] {
                    image.fill(CGRect(x: column * 4, y: 44 - (row + 1) * 4, width: 4, height: 4))
                }
            }
            let pack = try PetPackLoader.load(directory: directory)
            XCTAssertEqual(pack.rows, 11)
            XCTAssertEqual(pack.id, "v2-test")
            XCTAssertEqual(pack.name, "Pet Test")
            XCTAssertEqual(pack.standardClips[.idle]?.loop, [0])
            XCTAssertEqual(pack.standardClips[.runningRight]?.loop, [8])
            XCTAssertNil(pack.standardClips[.runningLeft])
            XCTAssertTrue(pack.clip(.walk, facingRight: false).flipped)
            XCTAssertEqual(pack.clips[.sidePeek], pack.clips[.idle])
        }
    }

    func testRejectsTraversalAbsoluteAndSymlinkedFilesOrDirectories() throws {
        try inTemporaryDirectory { parent in
            let pack = parent.appendingPathComponent("pack")
            try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: false)
            try png(width: 16, height: 8, at: parent.appendingPathComponent("outside.png"))
            for path in ["../outside.png", "/private/tmp/outside.png", "assets/../outside.png", "x\\file.png"] {
                try writeNative(pack, overrides: ["spritesheetPath": path])
                XCTAssertThrowsError(try PetPackLoader.load(directory: pack)) {
                    XCTAssertEqual($0 as? PetPackLoader.Error, .unsafePath(path))
                }
            }
            let link = pack.appendingPathComponent("linked.png")
            try FileManager.default.createSymbolicLink(at: link,
                withDestinationURL: parent.appendingPathComponent("outside.png"))
            try writeNative(pack, overrides: ["spritesheetPath": "linked.png"])
            XCTAssertThrowsError(try PetPackLoader.load(directory: pack)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .unsafePath("linked.png"))
            }
            try FileManager.default.createSymbolicLink(at: pack.appendingPathComponent("linked-dir"),
                                                       withDestinationURL: parent)
            try writeNative(pack, overrides: ["spritesheetPath": "linked-dir/outside.png"])
            XCTAssertThrowsError(try PetPackLoader.load(directory: pack)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .unsafePath("linked-dir/outside.png"))
            }
        }
    }

    func testRejectsFrameLimitsOverflowCyclesAndMissingIdle() throws {
        try inTemporaryDirectory { directory in
            try writeNative(directory, overrides: ["grid": ["columns": Int.max, "rows": Int.max]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidGrid)
            }
            try writeNative(directory, overrides: ["animations": ["idle": ["loop": Array(repeating: 0, count: 129)]]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidFrames("idle"))
            }
            try writeNative(directory, overrides: ["animations": ["idle": ["loop": [-1, 2]]]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory))
            try writeNative(directory, overrides: ["fallbacks": ["work": "media", "media": "work"]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidFallback("work"))
            }
            try writeNative(directory, overrides: ["animations": ["walk": ["loop": [0]]]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .missingIdle)
            }
        }
    }

    func testRejectsOversizeAtlasCorruptPngAndIncompatibleGrid() throws {
        try inTemporaryDirectory { directory in
            try writeNative(directory)
            let atlas = directory.appendingPathComponent("atlas.png")
            try png(width: 4097, height: 1, at: atlas)
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .tooLarge("atlas.png"))
            }
            try Data("invalid".utf8).write(to: atlas)
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidImage("atlas.png"))
            }
            try png(width: 15, height: 8, at: atlas)
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidGrid)
            }
            try png(width: 16, height: 8, at: atlas) { _ in }
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .missingIdle)
            }
        }
    }

    func testLooseFramesPlayFoldersAndDoNotMirrorRuns() throws {
        try inTemporaryDirectory { directory in
            let counts = [
                "idle": 2, "walk_left": 2, "run_left": 1, "run_right": 1, "waving": 1,
                "jumping": 1, "review": 1, "watch_tv": 1, "waiting": 1, "eat": 1,
                "play_phone": 1, "failed": 2
            ]
            var states: [String: Any] = [:]
            for (offset, entry) in counts.sorted(by: { $0.key < $1.key }).enumerated() {
                let folder = directory.appendingPathComponent("frames/\(entry.key)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for number in 1...entry.value {
                    try png(width: 4, height: 4, at: folder.appendingPathComponent(String(format: "%02d.png", number))) { image in
                        image.setFillColor(red: CGFloat(offset + 1) / 20, green: CGFloat(number) / 5, blue: 0.3, alpha: 1)
                        image.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
                    }
                }
                states[entry.key] = [
                    "dir": "frames/\(entry.key)", "frames": entry.value, "fps": 8,
                    "loop": entry.key != "failed"
                ]
            }
            try json([
                "schemaVersion": "1.0", "id": "loose-fox", "name": "Loose Fox",
                "frameSize": [4, 4], "baselineRatio": 0.88, "states": states
            ], at: directory.appendingPathComponent("pet.json"))

            let pack = try PetPackLoader.load(directory: directory)
            XCTAssertEqual(pack.id, "loose-fox")
            XCTAssertEqual(pack.name, "Loose Fox")
            XCTAssertNil(pack.atlas)
            XCTAssertFalse(pack.usesSpriteDirections)
            XCTAssertEqual(pack.frameWidth, 4)
            XCTAssertEqual(pack.frameHeight, 4)
            XCTAssertEqual(pack.anchor.x, 0.5, accuracy: 0.001)
            XCTAssertEqual(pack.anchor.y, 0.88, accuracy: 0.001)
            XCTAssertEqual(pack.looseFrames.count, 15)
            XCTAssertEqual(pack.clips[.idle]?.loop.count, 2)
            XCTAssertEqual(pack.clips[.idle]?.frameDuration, .milliseconds(125))
            XCTAssertEqual(pack.clip(.walk, facingRight: false).clip.loop, pack.stateClips["walk_left"]?.loop)
            XCTAssertFalse(pack.clip(.walk, facingRight: false).flipped)
            XCTAssertTrue(pack.clip(.walk, facingRight: true).flipped)
            XCTAssertNotEqual(pack.clip(.walk, facingRight: true).clip.loop, pack.standardClips[.runningRight]?.loop)
            XCTAssertNotEqual(pack.standardClips[.runningLeft]?.loop, pack.standardClips[.runningRight]?.loop)
            XCTAssertEqual(pack.clips[.talk]?.loop, pack.stateClips["waving"]?.loop)
            XCTAssertEqual(pack.clips[.media]?.loop, pack.stateClips["watch_tv"]?.loop)
            XCTAssertEqual(pack.clips[.work]?.loop, pack.stateClips["review"]?.loop)
            XCTAssertEqual(pack.clips[.drag]?.loop, pack.stateClips["jumping"]?.loop)
            XCTAssertEqual(pack.clips[.sidePeek]?.loop, pack.stateClips["waiting"]?.loop)
            XCTAssertTrue(pack.clip(.sidePeek, facingRight: true).flipped)
            XCTAssertEqual(pack.clip(.media, facingRight: false, reaction: .waiting).clip.loop,
                           pack.stateClips["waiting"]?.loop)
            XCTAssertEqual(pack.stateClips["failed"]?.start.count, 1)
            XCTAssertEqual(pack.stateClips["failed"]?.loop.count, 1)
            XCTAssertEqual(pack.stateClips["eat"]?.loop.count, 1)
            XCTAssertEqual(pack.stateClips["play_phone"]?.loop.count, 1)
            XCTAssertNotNil(pack.frame(0))
            XCTAssertNil(pack.frame(15))
        }
    }

    func testLoopRangeSplitsIntroGaitAndOutroAndRejectsABrokenRange() throws {
        try inTemporaryDirectory { directory in
            let idleDir = directory.appendingPathComponent("frames/idle", isDirectory: true)
            let walkDir = directory.appendingPathComponent("frames/walk_left", isDirectory: true)
            try FileManager.default.createDirectory(at: idleDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: walkDir, withIntermediateDirectories: true)
            for number in 1...2 {
                try png(width: 4, height: 4, at: idleDir.appendingPathComponent(String(format: "%02d.png", number)))
            }
            for number in 1...8 {
                try png(width: 4, height: 4, at: walkDir.appendingPathComponent(String(format: "%02d.png", number)))
            }
            try json([
                "schemaVersion": "1.0", "id": "gait-fox", "name": "Gait Fox",
                "frameSize": [4, 4], "baselineRatio": 0.88,
                "states": [
                    "idle": ["dir": "frames/idle", "frames": 2, "fps": 8, "loop": true],
                    "walk_left": [
                        "dir": "frames/walk_left", "frames": 8, "fps": 8, "loop": true,
                        "loopStart": 3, "loopEnd": 6
                    ]
                ]
            ], at: directory.appendingPathComponent("pet.json"))
            let pack = try PetPackLoader.load(directory: directory)
            let walk = try XCTUnwrap(pack.stateClips["walk_left"])
            XCTAssertEqual(walk.start.count, 2)
            XCTAssertEqual(walk.loop.count, 4)
            XCTAssertEqual(walk.end.count, 2)
            XCTAssertEqual(walk.start + walk.loop + walk.end, Array(2..<10))

            try json([
                "schemaVersion": "1.0", "id": "gait-fox", "name": "Gait Fox",
                "frameSize": [4, 4], "baselineRatio": 0.88,
                "states": [
                    "idle": ["dir": "frames/idle", "frames": 2, "fps": 8, "loop": true],
                    "walk_left": [
                        "dir": "frames/walk_left", "frames": 8, "fps": 8, "loop": true,
                        "loopStart": 6, "loopEnd": 3
                    ]
                ]
            ], at: directory.appendingPathComponent("pet.json"))
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidFrames("walk_left"))
            }
        }
    }

    func testDecodedBytesPerPixelChargesSixteenBitAsEightBytes() {
        XCTAssertEqual(PetPackLoader.decodedBytesPerPixel(depth: 8, bitsPerPixel: 32), 4)
        XCTAssertEqual(PetPackLoader.decodedBytesPerPixel(depth: 16, bitsPerPixel: 64), 8)
        XCTAssertEqual(PetPackLoader.decodedBytesPerPixel(depth: 16, bitsPerPixel: nil), 8)
    }

    func testLooseFramesRejectSixteenBitByteBudgetBeforeDecode() throws {
        try inTemporaryDirectory { directory in
            let idle = directory.appendingPathComponent("frames/idle")
            try FileManager.default.createDirectory(at: idle, withIntermediateDirectories: true)
            try png(width: 4096, height: 4096, bitsPerComponent: 16, at: idle.appendingPathComponent("01.png"))
            try png(width: 4096, height: 4096, bitsPerComponent: 16, at: idle.appendingPathComponent("02.png"))
            try json([
                "id": "bad", "name": "Bad",
                "states": ["idle": ["dir": "frames/idle", "frames": 2, "fps": 8]]
            ], at: directory.appendingPathComponent("pet.json"))
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .tooLarge("idle"))
            }
        }
    }

    func testLooseFramesWithoutDeclaredSizeRejectPixelBudgetBeforeDecode() throws {
        try inTemporaryDirectory { directory in
            let idle = directory.appendingPathComponent("frames/idle")
            try FileManager.default.createDirectory(at: idle, withIntermediateDirectories: true)
            for number in 1...4 {
                try png(width: 4096, height: 4096, at: idle.appendingPathComponent(String(format: "%02d.png", number)))
            }
            try json([
                "id": "bad", "name": "Bad",
                "states": ["idle": ["dir": "frames/idle", "frames": 4, "fps": 8]]
            ], at: directory.appendingPathComponent("pet.json"))
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .tooLarge("idle"))
            }
        }
    }

    func testLooseFramesRejectEscapeSymlinkBlankIdleAndBadCounts() throws {
        try inTemporaryDirectory { directory in
            func write(_ states: [String: Any]) throws {
                try json(["id": "bad", "name": "Bad", "states": states],
                         at: directory.appendingPathComponent("pet.json"))
            }
            try write(["idle": ["dir": "../outside", "frames": 1, "fps": 8]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .unsafePath("../outside/01.png"))
            }
            try write(["idle": ["dir": "frames/idle", "frames": 65, "fps": 8]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidFrames("idle"))
            }
            try write(["walk": ["dir": "frames/walk", "frames": 1, "fps": 8]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .missingIdle)
            }

            let idle = directory.appendingPathComponent("frames/idle")
            try FileManager.default.createDirectory(at: idle, withIntermediateDirectories: true)
            try png(width: 4, height: 4, at: idle.appendingPathComponent("01.png")) { image in
                image.clear(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
            try write(["idle": ["dir": "frames/idle", "frames": 1, "fps": 8]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .missingIdle)
            }

            try png(width: 4, height: 4, at: idle.appendingPathComponent("01.png"))
            try write(["idle": ["dir": "frames/idle", "frames": 2, "fps": 8]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .missing("frames/idle/02.png"))
            }

            try json([
                "id": "bad", "name": "Bad", "frameSize": [4096, 4096],
                "states": [
                    "idle": ["dir": "frames/idle", "frames": 64, "fps": 8],
                    "walk_left": ["dir": "frames/walk", "frames": 64, "fps": 8]
                ]
            ], at: directory.appendingPathComponent("pet.json"))
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .tooLarge("idle"))
            }
            var overflow: [String: Any] = ["idle": ["dir": "frames/idle", "frames": 1, "fps": 8]]
            for index in 1...16 {
                overflow["s\(index)"] = ["dir": "frames/s\(index)", "frames": 64, "fps": 8]
            }
            try write(overflow)
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                guard case .tooLarge = $0 as? PetPackLoader.Error else {
                    return XCTFail("expected tooLarge, got \($0)")
                }
            }

            try png(width: 2, height: 2, at: idle.appendingPathComponent("02.png"))
            try write([
                "idle": ["dir": "frames/idle", "frames": 2, "fps": 8, "frameSize": [4, 4]]
            ])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .invalidFrames("idle"))
            }

            let outside = directory.appendingPathComponent("outside.png")
            try png(width: 4, height: 4, at: outside)
            try FileManager.default.removeItem(at: idle.appendingPathComponent("01.png"))
            try FileManager.default.createSymbolicLink(at: idle.appendingPathComponent("01.png"),
                                                       withDestinationURL: outside)
            try write(["idle": ["dir": "frames/idle", "frames": 1, "fps": 8]])
            XCTAssertThrowsError(try PetPackLoader.load(directory: directory)) {
                XCTAssertEqual($0 as? PetPackLoader.Error, .unsafePath("frames/idle/01.png"))
            }
        }
    }

    func testBocchiGuitarPackLoadsEveryLooseStateWhenPresent() throws {
        let directory = try XCTUnwrap(PetPackLoader.bundledDirectory())
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("pet.json").path) else {
            throw XCTSkip("内置包缺少 pet.json")
        }
        let pack = try PetPackLoader.load(directory: directory)
        XCTAssertEqual(pack.id, "bocchi-guitar-v2")
        XCTAssertGreaterThanOrEqual(pack.stateClips.count, 17)
        XCTAssertEqual(pack.looseFrames.count, pack.stateClips.count * 24)
        XCTAssertEqual(pack.frameWidth, 256)
        XCTAssertEqual(pack.frameHeight, 256)
        XCTAssertEqual(pack.anchor.y, 0.88, accuracy: 0.001)
        for name in ["idle", "walk_left", "run_left", "run_right", "waving", "eat", "play_phone",
                     "drag", "play_guitar", "play_game", "strumming_guitar", "strumming_guitar_2"] {
            let clip = try XCTUnwrap(pack.stateClips[name], name)
            XCTAssertEqual(clip.start.count + clip.loop.count + clip.end.count, 24, name)
            XCTAssertFalse(clip.loop.isEmpty, name)
            XCTAssertEqual(clip.frameDuration, .milliseconds(125), name)
        }
        XCTAssertTrue(pack.clip(.walk, facingRight: true).flipped)
        XCTAssertFalse(pack.clip(.walk, facingRight: false).flipped)
        XCTAssertNotEqual(pack.clip(.walk, facingRight: false).clip.loop, pack.standardClips[.runningLeft]?.loop)
        XCTAssertNotEqual(pack.clip(.walk, facingRight: true).clip.loop, pack.standardClips[.runningRight]?.loop)
        XCTAssertEqual(pack.clips[.sidePeek]?.loop, pack.stateClips["waiting"]?.loop)
        XCTAssertNotNil(pack.frame(0))
        XCTAssertNil(pack.frame(pack.looseFrames.count))
    }

    @MainActor
    func testImportRemembersFolderAndInvalidReplacementRestoresBuiltInBocchi() throws {
        try inTemporaryDirectory { directory in
            let domain = "PixelPet.Tests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            let desktop = PetDesktopController(defaults: defaults)
            try writeNative(directory)
            try png(width: 16, height: 8, at: directory.appendingPathComponent("atlas.png"))
            desktop.loadPack(from: directory)
            XCTAssertEqual(desktop.petName, "Fixture")
            XCTAssertFalse(desktop.isUsingBuiltIn)
            XCTAssertEqual(defaults.string(forKey: PetDesktopPreferences.skinPathKey), directory.path)

            desktop.loadPack(from: directory.appendingPathComponent("missing"))
            XCTAssertEqual(desktop.petName, "Bocchi 后藤ひとり")
            XCTAssertTrue(desktop.isUsingBuiltIn)
            XCTAssertNotNil(desktop.packMessage)
            XCTAssertNil(defaults.string(forKey: PetDesktopPreferences.skinPathKey))
            let expected = PetWindowGeometry.windowSize(frameWidth: 256, frameHeight: 256, anchorY: 0.88)
            XCTAssertEqual(desktop.windowSize, expected)
        }
    }

    @MainActor
    func testDefaultStartSizesTheOverlayForThe256Bocchi() throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let desktop = PetDesktopController(defaults: defaults)
        desktop.start()
        let expected = PetWindowGeometry.windowSize(frameWidth: 256, frameHeight: 256, anchorY: 0.88)
        XCTAssertEqual(expected, CGSize(width: 256, height: 353))
        XCTAssertEqual(desktop.windowSize, expected)
        XCTAssertEqual(desktop.overlayPanel?.frame.size, expected)
    }

    func testNamedPosesFallBackToSemanticActionsOnAtlasPacks() throws {
        try inTemporaryDirectory { directory in
            try writeNative(directory)
            try png(width: 16, height: 8, at: directory.appendingPathComponent("atlas.png"))
            let pack = try PetPackLoader.load(directory: directory)
            let review = PetPose.semantic("review")
            XCTAssertEqual(review.action, .work)
            XCTAssertEqual(
                pack.clip(review.action, facingRight: false, reaction: review.reaction, stateName: review.stateName).clip,
                pack.clips[.work]
            )
            let wave = PetPose.semantic("waving")
            XCTAssertEqual(wave.action, .talk)
            XCTAssertEqual(
                pack.clip(wave.action, facingRight: false, reaction: wave.reaction, stateName: wave.stateName).clip,
                pack.clips[.talk]
            )
            let run = PetPose.semantic("run_right")
            XCTAssertEqual(run.action, .walk)
            XCTAssertTrue(run.facingRight)
            let walked = pack.clip(run.action, facingRight: run.facingRight, stateName: run.stateName)
            XCTAssertEqual(walked.clip, pack.clips[.walk])
            XCTAssertTrue(walked.flipped)
        }
    }

    private func writeNative(_ directory: URL, overrides: [String: Any] = [:]) throws {
        let value: [String: Any] = [
            "schemaVersion": 1, "id": "fixture", "displayName": "Fixture", "license": "CC0-1.0",
            "spritesheetPath": "atlas.png", "grid": ["columns": 2, "rows": 1],
            "anchor": ["x": 0.25, "y": 0.875], "flipHorizontal": true, "fallbacks": [:],
            "animations": ["idle": ["loop": [0]], "talk": ["start": [0], "loop": [1], "end": [0]]]
        ]
        try json(value.merging(overrides) { _, override in override },
                 at: directory.appendingPathComponent("manifest.json"))
    }

    private func json(_ value: [String: Any], at url: URL) throws {
        try JSONSerialization.data(withJSONObject: value).write(to: url)
    }

    private func png(width: Int, height: Int, bitsPerComponent: Int = 8, at url: URL,
                     draw: ((CGContext) -> Void)? = nil) throws {
        let bytesPerPixel = bitsPerComponent == 16 ? 8 : 4
        let bitmap: UInt32 = bitsPerComponent == 16
            ? CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue
        let image = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                           bitsPerComponent: bitsPerComponent,
                                           bytesPerRow: width * bytesPerPixel,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: bitmap))
        image.setFillColor(red: 1, green: 0.4, blue: 0.1, alpha: 1)
        if let draw { draw(image) }
        else { image.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(image.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
    }

    private func inTemporaryDirectory(_ work: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        try work(url)
    }
}
