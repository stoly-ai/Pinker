import AppKit
import Carbon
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
        let input = try XCTUnwrap(hud.contentView?.subviews.compactMap { $0 as? NSTextView }.first)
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

    @MainActor
    func testCarbonRegistersRejectsDuplicatesAndCanRegisterAgain() throws {
        let manager = HotkeyManager()
        defer { manager.unregister() }
        try manager.register()
        XCTAssertTrue(manager.isRegistered)
        for shortcut in HotkeyManager.Shortcut.allCases {
            XCTAssertEqual(try manager.checkDuplicateRegistration(shortcut), OSStatus(eventHotKeyExistsErr))
        }

        manager.unregister()
        XCTAssertFalse(manager.isRegistered)
        try manager.register()
        XCTAssertTrue(manager.isRegistered)
    }

    @MainActor
    func testCarbonRollsBackAfterSecondShortcutConflicts() throws {
        let target = GetApplicationEventTarget()
        var blocker: EventHotKeyRef?
        let modifiers = UInt32(controlKey | optionKey)
        let options = UInt32(kEventHotKeyExclusive)
        XCTAssertEqual(
            RegisterEventHotKey(UInt32(kVK_ANSI_K), modifiers, EventHotKeyID(signature: 0x4D305453, id: 1),
                                target, options, &blocker), noErr
        )
        let registeredBlocker = try XCTUnwrap(blocker)
        defer { UnregisterEventHotKey(registeredBlocker) }

        let manager = HotkeyManager()
        XCTAssertThrowsError(try manager.register()) { error in
            guard case HotkeyManager.RegistrationError.shortcut(.textInput, let status) = error else {
                return XCTFail("Expected a Ctrl–Option–K conflict, got \(error)")
            }
            XCTAssertEqual(status, OSStatus(eventHotKeyExistsErr))
        }
        XCTAssertFalse(manager.isRegistered)

        var space: EventHotKeyRef?
        XCTAssertEqual(
            RegisterEventHotKey(UInt32(kVK_Space), modifiers, EventHotKeyID(signature: 0x4D305453, id: 2),
                                target, options, &space), noErr
        )
        if let space { XCTAssertEqual(UnregisterEventHotKey(space), noErr) }
    }

    @MainActor
    func testCarbonEventDispatchConsumesRepeatsAndIgnoresForeignSignature() throws {
        let manager = HotkeyManager()
        defer { manager.unregister() }
        try manager.register()

        var edges: [String] = []
        manager.onEdge = { edges.append("\($0.rawValue)-\($1)") }
        func send(_ kind: Int, id: HotkeyManager.Shortcut, signature: OSType = HotkeyManager.signature) throws -> OSStatus {
            var event: EventRef?
            XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, 0, &event), noErr)
            let created = try XCTUnwrap(event)
            defer { ReleaseEvent(created) }
            var hotkeyID = EventHotKeyID(signature: signature, id: id.rawValue)
            XCTAssertEqual(
                SetEventParameter(
                    created, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    MemoryLayout<EventHotKeyID>.size, &hotkeyID
                ), noErr
            )
            return SendEventToEventTarget(created, GetApplicationEventTarget())
        }

        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk, signature: 0xFFFFFFFF), OSStatus(eventNotHandledErr))
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .textInput), noErr)
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .textInput), noErr)
        XCTAssertEqual(try send(kEventHotKeyPressed, id: .pushToTalk), noErr)
        XCTAssertEqual(try send(kEventHotKeyReleased, id: .pushToTalk), noErr)
        XCTAssertEqual(edges, ["1-pressed", "2-pressed", "1-released", "2-released", "1-pressed", "1-released"])
    }
}
