import AppKit
import XCTest
@testable import PixelPet

final class M0DesktopAndVoiceProbeTests: XCTestCase {
    @MainActor
    func testPanelPoliciesAndSharingSwitch() {
        let overlay = PetOverlayPanel()
        let hud = BubbleHUDPanel { _ in XCTFail("Creating a panel must not submit text") }

        for panel in [overlay as NSPanel, hud as NSPanel] {
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(panel.styleMask.contains(.titled))
            XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
            XCTAssertEqual(panel.level, .floating)
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertFalse(panel.canBecomeMain)
        }

        XCTAssertFalse(overlay.canBecomeKey)
        XCTAssertTrue(hud.canBecomeKey)
        XCTAssertEqual(overlay.frame.size, NSSize(width: 128, height: 128))
        XCTAssertEqual(overlay.sharingType, .readOnly)
        let excluded = overlay.applyingCaptureExclusion(true)
        XCTAssertEqual(excluded.sharingType, .none)
        let restored = excluded.applyingCaptureExclusion(false)
        XCTAssertEqual(restored.sharingType, .readOnly)
        XCTAssertEqual(restored.frame, overlay.frame)
    }

    @MainActor
    func testHUDSubmitEscapeAndFirstMouse() throws {
        var submitted: [String] = []
        let hud = BubbleHUDPanel { submitted.append($0) }
        let input = hud.inputForTests
        XCTAssertTrue(input.acceptsFirstMouse(for: nil))

        input.string = " 你好 "
        XCTAssertTrue(hud.textView(input, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitted, ["你好"])
        XCTAssertEqual(input.string, "")

        input.string = "取消"
        XCTAssertTrue(hud.textView(input, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(submitted, ["你好"])
        XCTAssertEqual(input.string, "")
    }
}
