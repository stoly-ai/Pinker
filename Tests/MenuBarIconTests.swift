import AppKit
import XCTest
@testable import PixelPet

final class MenuBarIconTests: XCTestCase {
    func testBundledMenuBarIconIsColorAnimePortraitNotTemplate() throws {
        let root = try XCTUnwrap(PetPackLoader.bundledDirectory())
        let url = root.appendingPathComponent("menubar-bocchi.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.path)

        let image = MenuBarIcon.makeImage()
        XCTAssertFalse(image.isTemplate)
        XCTAssertEqual(image.size, MenuBarIcon.pointSize)

        let source = try XCTUnwrap(NSImage(contentsOf: url))
        let tiff = try XCTUnwrap(source.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        XCTAssertEqual(bitmap.pixelsWide, 100)
        XCTAssertEqual(bitmap.pixelsHigh, 100)

        var colorful = 0
        var opaque = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y) else { continue }
                guard color.alphaComponent > 0.5 else { continue }
                opaque += 1
                let red = color.redComponent
                let green = color.greenComponent
                let blue = color.blueComponent
                let spread = max(red, green, blue) - min(red, green, blue)
                if spread > 0.2 { colorful += 1 }
            }
        }
        XCTAssertGreaterThan(opaque, 800, "head crop should fill the square")
        XCTAssertGreaterThan(colorful, 400, "menu bar icon must stay full-color, not a template silhouette")
    }
}
