import AppKit
import XCTest
@testable import PixelPet

final class MenuBarIconTests: XCTestCase {
    func testBundledMenuBarIconUsesProvidedAnimePortrait() throws {
        let root = try XCTUnwrap(PetPackLoader.bundledDirectory())
        let url = root.appendingPathComponent("menubar-bocchi.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.path)

        let image = MenuBarIcon.makeImage()
        XCTAssertFalse(image.isTemplate)
        XCTAssertEqual(image.size, MenuBarIcon.pointSize)

        let source = try XCTUnwrap(NSImage(contentsOf: url))
        let tiff = try XCTUnwrap(source.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        XCTAssertEqual(bitmap.pixelsWide, 256)
        XCTAssertEqual(bitmap.pixelsHigh, 256)

        var transparent = 0
        var light = 0
        var ink = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y) else { continue }
                if color.alphaComponent < 0.1 {
                    transparent += 1
                    continue
                }
                guard color.alphaComponent > 0.5 else { continue }
                let luminance = 0.2126 * color.redComponent
                    + 0.7152 * color.greenComponent
                    + 0.0722 * color.blueComponent
                if luminance > 0.8 { light += 1 }
                if luminance < 0.75 { ink += 1 }
            }
        }
        XCTAssertGreaterThan(transparent, 2000, "corners must stay transparent for the menu bar")
        XCTAssertGreaterThan(light, 4000, "the provided portrait fill must remain")
        XCTAssertGreaterThan(ink, 40, "eyes and outlines must remain")
    }
}
