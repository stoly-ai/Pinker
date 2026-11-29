import AppKit
import ServiceManagement
import XCTest
@testable import PixelPet

final class PetDesktopInteractionTests: XCTestCase {
    func testTapPetAndDragHaveMutuallyExclusiveOutcomes() {
        let start = CGPoint(x: 40, y: 72)
        let head = CGRect(x: 15, y: 55, width: 70, height: 44)
        var tap = PetPointerGesture(start: start, at: 1, head: head)
        XCTAssertNil(tap.move(to: CGPoint(x: 42, y: 71), at: 1.1))
        XCTAssertEqual(tap.end(at: start, time: 1.12), .tap)

        var pet = PetPointerGesture(start: start, at: 1, head: head)
        XCTAssertNil(pet.move(to: CGPoint(x: 48, y: 72), at: 1.06))
        XCTAssertNil(pet.move(to: CGPoint(x: 40, y: 72), at: 1.12))
        XCTAssertEqual(pet.move(to: CGPoint(x: 48, y: 72), at: 1.18), .pet)
        XCTAssertNil(pet.end(at: start, time: 1.2))

        var drag = PetPointerGesture(start: start, at: 1, head: head)
        let outside = CGPoint(x: 70, y: 46)
        XCTAssertNil(drag.move(to: outside, at: 1.2))
        XCTAssertEqual(drag.move(to: outside, at: 1.27), .beginDrag)
        XCTAssertEqual(drag.move(to: start, at: 1.5), .moveDrag)
        XCTAssertEqual(drag.end(at: start, time: 1.7), .endDrag)
    }

    @MainActor
    func testNonactivatingPanelRoutesFirstDragAndClick() throws {
        let panel = PetOverlayPanel()
        let view = try XCTUnwrap(panel.contentView)
        let local = CGPoint(x: 40, y: 34)
        let target = try XCTUnwrap(view.hitTest(local))
        XCTAssertTrue(target.acceptsFirstMouse(for: nil))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        var events: [PetStateEvent] = []
        var grab: CGPoint?
        panel.onEvent = { events.append($0) }
        panel.onDragGrab = { grab = $0 }

        func event(_ type: NSEvent.EventType, _ point: CGPoint, _ time: TimeInterval) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: time,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: 1))
        }

        let moved = CGPoint(x: 65, y: 48)
        target.mouseDown(with: try event(.leftMouseDown, local, 1))
        target.mouseDragged(with: try event(.leftMouseDragged, moved, 1.27))
        target.mouseUp(with: try event(.leftMouseUp, moved, 1.4))
        XCTAssertEqual(grab, panel.convertPoint(toScreen: local))
        let screenPoint = panel.convertPoint(toScreen: moved)
        XCTAssertEqual(events, [.dragBegan, .dragged(screenLocation: screenPoint),
                                .dragEnded(screenLocation: screenPoint)])

        events.removeAll()
        target.mouseDown(with: try event(.leftMouseDown, local, 2))
        target.mouseUp(with: try event(.leftMouseUp, local, 2.1))
        XCTAssertEqual(events, [.tapped])
    }

    func testLargeFramesStayAtNativePixelsWhileTheFoxWindowStaysCompact() {
        XCTAssertEqual(PetWindowGeometry.spriteSize(frameWidth: 32, frameHeight: 32), CGSize(width: 96, height: 96))
        XCTAssertEqual(PetWindowGeometry.windowSize(frameWidth: 32, frameHeight: 32, anchorY: 0.875),
                       CGSize(width: 128, height: 128))
        XCTAssertEqual(PetWindowGeometry.spriteSize(frameWidth: 256, frameHeight: 256), CGSize(width: 256, height: 256))
        XCTAssertEqual(PetWindowGeometry.windowSize(frameWidth: 256, frameHeight: 256, anchorY: 0.88),
                       CGSize(width: 256, height: 256))
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let peek = PetWindowGeometry.dock(.right, peeking: true, y: 40, in: screen,
                                          window: CGSize(width: 256, height: 256))
        XCTAssertEqual(peek.width, 124)
        XCTAssertEqual(peek.height, 256)
        XCTAssertEqual(peek.maxX, screen.maxX)
    }

    func testDockAndWalkUseVisibleFrameIncludingNegativeDisplayCoordinates() {
        let screen = CGRect(x: -1600, y: 52, width: 1600, height: 800)
        let aboveRight = CGPoint(x: 40, y: 950)
        let farLeftLow = CGPoint(x: -1700, y: 0)
        XCTAssertEqual(PetWindowGeometry.origin(aboveRight, in: screen), CGPoint(x: -128, y: 724))
        XCTAssertEqual(PetWindowGeometry.origin(farLeftLow, in: screen), CGPoint(x: -1600, y: 52))
        XCTAssertEqual(PetWindowGeometry.edge(for: farLeftLow, pointer: CGPoint(x: -1599, y: 300),
                                              in: screen), .left)
        XCTAssertEqual(PetWindowGeometry.edge(for: aboveRight, pointer: CGPoint(x: -1, y: 300),
                                              in: screen), .right)
        XCTAssertNil(PetWindowGeometry.edge(for: CGPoint(x: -820, y: 200), pointer: .zero, in: screen))

        for edge in [PetScreenEdge.left, .right] {
            let hidden = PetWindowGeometry.dock(edge, peeking: false, y: 999, in: screen)
            let peek = PetWindowGeometry.dock(edge, peeking: true, y: 0, in: screen)
            XCTAssertEqual(hidden.width, 14)
            XCTAssertEqual(peek.width, 62)
            XCTAssertTrue(screen.insetBy(dx: 0, dy: 56).contains(hidden))
            XCTAssertTrue(screen.insetBy(dx: 0, dy: 56).contains(peek))
            let origin = PetWindowGeometry.returnOrigin(from: hidden, edge: edge, in: screen)
            XCTAssertTrue(screen.contains(CGRect(origin: origin, size: PetWindowGeometry.desktopSize)))
            if edge == .left { XCTAssertEqual(hidden.minX, screen.minX) }
            else { XCTAssertEqual(hidden.maxX, screen.maxX) }
        }
    }

    @MainActor
    func testLifecycleDeduplicatesNotificationSourcesAndDetectsDisplayChange() {
        var events: [PetStateEvent] = []
        let observer = SystemLifecycleObserver(events: { events.append($0) }, motionChanged: { _ in })
        observer.receive(NSWorkspace.sessionDidResignActiveNotification)
        observer.receive(NSWorkspace.sessionDidResignActiveNotification)
        observer.receive(Notification.Name("com.apple.screenIsLocked"))
        observer.receive(NSWorkspace.screensDidSleepNotification)
        observer.receive(Notification.Name("com.apple.screensaver.didstart"))
        observer.receive(Notification.Name("com.apple.screenIsUnlocked"))
        observer.receive(NSWorkspace.sessionDidBecomeActiveNotification)
        observer.receive(NSWorkspace.screensDidWakeNotification)
        observer.receive(Notification.Name("com.apple.screensaver.didstop"))
        observer.receive(NSApplication.didChangeScreenParametersNotification)
        XCTAssertEqual(events, [
            .systemPauseChanged(reason: .screenLock, isPaused: true),
            .systemPauseChanged(reason: .screenLock, isPaused: true),
            .systemPauseChanged(reason: .displaySleep, isPaused: true),
            .systemPauseChanged(reason: .screenSaver, isPaused: true),
            .systemPauseChanged(reason: .screenLock, isPaused: false),
            .systemPauseChanged(reason: .screenLock, isPaused: false),
            .systemPauseChanged(reason: .displaySleep, isPaused: false),
            .systemPauseChanged(reason: .screenSaver, isPaused: false),
            .displaysChanged
        ])
    }

    @MainActor
    func testLoginItemActionsOnlyUseInjectedServiceAndRespectPendingApproval() throws {
        var status = SMAppService.Status.notRegistered
        var actions: [String] = []
        let login = LoginItemControl(status: { status }, register: {
            actions.append("register")
            status = .requiresApproval
        }, unregister: {
            actions.append("unregister")
            status = .notRegistered
        })
        try login.setEnabled(false)
        try login.setEnabled(true)
        try login.setEnabled(true)
        try login.setEnabled(false)
        XCTAssertEqual(actions, ["register", "unregister"])
    }

    @MainActor
    func testDesktopSummonDefaultsOnAndPersistsTheSwitch() throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PetDesktopController(defaults: defaults)
        XCTAssertTrue(model.desktopSummonEnabled)
        XCTAssertTrue(PetDesktopPreferences.isDesktopSummonEnabled(in: defaults))
        model.setDesktopSummonEnabled(false)
        XCTAssertFalse(PetDesktopPreferences.isDesktopSummonEnabled(in: defaults))
        XCTAssertFalse(PetDesktopController(defaults: defaults).desktopSummonEnabled)
        let live = PetDesktopController(defaults: defaults)
        live.start()
        XCTAssertFalse(live.isSummonListening)
        live.setDesktopSummonEnabled(true)
        XCTAssertTrue(live.isSummonListening)
        live.setFocusHidden(true)
        XCTAssertFalse(live.isSummonListening)
        live.setFocusHidden(false)
        XCTAssertTrue(live.isSummonListening)
        live.setDesktopSummonEnabled(false)
        XCTAssertFalse(live.isSummonListening)
    }

    @MainActor
    func testDisplayChangeCancelsSummonWhileAmbientRefreshDoesNot() throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let desktop = PetDesktopController(defaults: defaults)
        desktop.start()
        let origin = try XCTUnwrap(desktop.overlayPanel?.frame.origin)
        desktop.summon(to: CGPoint(x: origin.x + 240, y: origin.y))
        XCTAssertTrue(desktop.isSummoning)
        desktop.noteAmbient(idleSeconds: 4, activity: .none)
        XCTAssertTrue(desktop.isSummoning)
        desktop.send(.displaysChanged)
        XCTAssertFalse(desktop.isSummoning)
    }

    @MainActor
    func testIncognitoSwitchPersistsOnlyThePreference() throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PetDesktopController(defaults: defaults)
        XCTAssertFalse(model.incognito)
        model.setIncognito(true)
        XCTAssertTrue(PetDesktopPreferences.isIncognito(in: defaults))
        XCTAssertEqual(Set(defaults.persistentDomain(forName: domain)?.keys.map { $0 } ?? []),
                       [PetDesktopPreferences.incognitoKey])
        XCTAssertTrue(PetDesktopController(defaults: defaults).incognito)
    }
}
