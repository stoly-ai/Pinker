import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PixelPet

final class PetPackLoaderTests: XCTestCase {
    func testBundledFoxContainsSevenDistinctClipsAndTransitions() throws {
        let pack = try PetPackLoader.bundled()
        XCTAssertEqual(pack.id, "default-pixel-fox")
        XCTAssertEqual(pack.license, "CC0-1.0")
        XCTAssertEqual(pack.name, "绿围巾小狐狸")
        XCTAssertEqual(pack.clips.count, 7)
        XCTAssertEqual(Set(pack.clips.values.compactMap { $0.loop.first }).count, 7)
        XCTAssertEqual(pack.frameWidth, 32)
        XCTAssertEqual(pack.frameHeight, 32)
        XCTAssertNotNil(pack.frame(55))
        XCTAssertNil(pack.frame(56))
        for action in [PetAction.drag, .sidePeek] {
            let clip = try XCTUnwrap(pack.clips[action])
            XCTAssertFalse(clip.start.isEmpty)
            XCTAssertFalse(clip.end.isEmpty)
        }
        XCTAssertFalse(pack.clip(.walk, facingRight: false).flipped)
        XCTAssertTrue(pack.clip(.walk, facingRight: true).flipped)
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

    @MainActor
    func testImportRemembersFolderAndInvalidReplacementRestoresBuiltInFox() throws {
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
            XCTAssertEqual(desktop.petName, "绿围巾小狐狸")
            XCTAssertTrue(desktop.isUsingBuiltIn)
            XCTAssertNotNil(desktop.packMessage)
            XCTAssertNil(defaults.string(forKey: PetDesktopPreferences.skinPathKey))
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

    private func png(width: Int, height: Int, at url: URL, draw: ((CGContext) -> Void)? = nil) throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                           bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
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
