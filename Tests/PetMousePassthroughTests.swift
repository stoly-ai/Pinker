import AppKit
import XCTest
@testable import PixelPet

@MainActor
final class PetMousePassthroughTests: XCTestCase {
    func testTransparentPaddingPassesClicksThroughAndOpaqueBodyCaptures() throws {
        let pack = try PetPackLoader.bundled()
        let panel = PetOverlayPanel(pack: pack)
        let size = PetWindowGeometry.windowSize(
            frameWidth: pack.frameWidth,
            frameHeight: pack.frameHeight,
            anchorY: pack.anchor.y
        )
        panel.setDesktopFrame(CGRect(origin: CGPoint(x: 200, y: 200), size: size))
        XCTAssertEqual(panel.spriteLayerFrameForTests.midX, size.width / 2, accuracy: 1,
                       "256 角色窗口拉大后精灵层必须重新居中，否则窗口正中会打到右侧透明边")

        // 默认未命中角色时应当穿透
        XCTAssertTrue(panel.ignoresMouseEvents)

        // 1. 窗口外部坐标 -> 穿透
        panel.updateMousePassthrough(at: CGPoint(x: 50, y: 50))
        XCTAssertTrue(panel.ignoresMouseEvents)

        // 2. 窗口左上角空白透明边距 -> 穿透（解决空白处挡住底层按钮的问题）
        let topLeftPadding = CGPoint(x: panel.frame.minX + 6, y: panel.frame.maxY - 6)
        panel.updateMousePassthrough(at: topLeftPadding)
        XCTAssertTrue(panel.ignoresMouseEvents)

        // 3. 角色躯干中心不透明像素 -> 捕获点击
        let bodyCenter = CGPoint(x: panel.frame.midX, y: panel.frame.minY + size.height * 0.42)
        panel.updateMousePassthrough(at: bodyCenter)
        XCTAssertFalse(panel.ignoresMouseEvents)

        // 4. 滑回空白区域 -> 立即恢复穿透
        panel.updateMousePassthrough(at: topLeftPadding)
        XCTAssertTrue(panel.ignoresMouseEvents)

        panel.orderOut(nil)
    }

    func testInteractionLockPreventsPassthroughDuringDrag() throws {
        let pack = try PetPackLoader.bundled()
        let panel = PetOverlayPanel(pack: pack)
        let size = PetWindowGeometry.windowSize(
            frameWidth: pack.frameWidth,
            frameHeight: pack.frameHeight,
            anchorY: pack.anchor.y
        )
        panel.setDesktopFrame(CGRect(origin: CGPoint(x: 200, y: 200), size: size))

        let farOutside = CGPoint(x: 10, y: 10)
        panel.setInteractionLockedForTests(true)
        panel.updateMousePassthrough(at: farOutside)
        XCTAssertFalse(panel.ignoresMouseEvents, "拖拽/摸头锁定期间不能意外穿透导致脱手")

        panel.setInteractionLockedForTests(false)
        panel.updateMousePassthrough(at: farOutside)
        XCTAssertTrue(panel.ignoresMouseEvents, "松手解锁后应恢复透明穿透")

        panel.orderOut(nil)
    }

    func testLostMouseUpUnlocksPassthroughLock() throws {
        let pack = try PetPackLoader.bundled()
        let panel = PetOverlayPanel(pack: pack)
        panel.beginHoldForTests()
        XCTAssertTrue(panel.isInteractionLockedForTests)
        panel.pollHoldForTests(pressedButtons: 0)
        XCTAssertFalse(panel.isInteractionLockedForTests, "漏掉 mouseUp 时应自动解锁，避免透明区永久挡点击")

        let farOutside = CGPoint(x: 10, y: 10)
        panel.updateMousePassthrough(at: farOutside)
        XCTAssertTrue(panel.ignoresMouseEvents)

        panel.beginHoldForTests()
        XCTAssertTrue(panel.isInteractionLockedForTests)
        panel.notifyApplicationWillResignActiveForTests()
        XCTAssertFalse(panel.isInteractionLockedForTests, "切走应用时应解开拖拽锁")
        panel.orderOut(nil)
    }
}
