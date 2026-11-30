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

        var hold = PetPointerGesture(start: start, at: 1, head: head)
        XCTAssertNil(hold.poll(at: start, time: 1.2))
        XCTAssertEqual(hold.poll(at: start, time: 1.28), .pet)
        XCTAssertNil(hold.end(at: start, time: 1.4))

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
        let local = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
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

    func testLargeFramesStayAtNativePixelsWhileTheCompactWindowStays128() {
        XCTAssertEqual(PetWindowGeometry.spriteSize(frameWidth: 32, frameHeight: 32), CGSize(width: 96, height: 96))
        XCTAssertEqual(PetWindowGeometry.windowSize(frameWidth: 32, frameHeight: 32, anchorY: 0.875),
                       CGSize(width: 128, height: 128))
        XCTAssertEqual(PetWindowGeometry.spriteSize(frameWidth: 256, frameHeight: 256), CGSize(width: 256, height: 256))
        XCTAssertEqual(PetWindowGeometry.windowSize(frameWidth: 256, frameHeight: 256, anchorY: 0.88),
                       CGSize(width: 256, height: 353))
        XCTAssertEqual(PetWindowGeometry.bubbleGap, 16)
        let head = PetWindowGeometry.spriteHeadHeight(frameWidth: 256, frameHeight: 256, anchorY: 0.88)
        XCTAssertEqual(head, 17 + 256 * 0.88 - 31, accuracy: 0.01)
        let window = CGRect(origin: .zero, size: CGSize(width: 256, height: 353))
        let hitbox = PetWindowGeometry.spriteHeadHitbox(in: window, frameWidth: 256, frameHeight: 256, anchorY: 0.88)
        XCTAssertTrue(hitbox.contains(CGPoint(x: 128, y: head - 20)))
        XCTAssertFalse(hitbox.contains(CGPoint(x: 128, y: 340)))
        let pet = CGRect(x: 100, y: 80, width: 256, height: 353)
        let origin = PetWindowGeometry.bubbleOrigin(
            size: CGSize(width: 180, height: 40), pet: pet, headHeight: head,
            in: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertEqual(origin.y, pet.minY + head + 16, accuracy: 0.01)
        XCTAssertEqual(origin.x, pet.midX - 90, accuracy: 0.01)
    }

    func testOriginClampsToVisibleFrameIncludingNegativeDisplayCoordinates() {
        let screen = CGRect(x: -1600, y: 52, width: 1600, height: 800)
        let aboveRight = CGPoint(x: 40, y: 950)
        let farLeftLow = CGPoint(x: -1700, y: 0)
        XCTAssertEqual(PetWindowGeometry.origin(aboveRight, in: screen), CGPoint(x: -128, y: 724))
        XCTAssertEqual(PetWindowGeometry.origin(farLeftLow, in: screen), CGPoint(x: -1600, y: 52))
        let origin = PetWindowGeometry.origin(CGPoint(x: -820, y: 200), in: screen)
        XCTAssertTrue(screen.contains(CGRect(origin: origin, size: PetWindowGeometry.desktopSize)))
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
    func testDisplayChangeCancelsIdleTravel() throws {
        let desktop = try liveDesktop()
        defer { desktop.setFocusHidden(true) }
        desktop.setReduceMotionForTests(false)
        desktop.beginIdleTravelForTests(right: true, running: true)
        XCTAssertTrue(desktop.isTravelingForTests)
        desktop.send(.displaysChanged)
        XCTAssertFalse(desktop.isTravelingForTests)
    }

    @MainActor
    func testChattingCancelsIdleWalkAndKeepsThePetStationary() async throws {
        let desktop = try liveDesktop()
        defer { desktop.setFocusHidden(true) }
        desktop.setReduceMotionForTests(false)
        let overlay = try XCTUnwrap(desktop.overlayPanel)
        let start = overlay.frame.origin
        desktop.beginIdleTravelForTests(right: true, running: true)
        try await waitUntil(originOf: desktop) { $0.x > start.x + 8 }
        desktop.setChatting(true)
        XCTAssertTrue(desktop.isChattingForTests)
        XCTAssertFalse(desktop.isTravelingForTests)
        XCTAssertEqual(desktop.heldPoseNameForTests, "waiting")
        let paused = overlay.frame.origin
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(overlay.frame.origin.x, paused.x, accuracy: 1)
        XCTAssertEqual(overlay.frame.origin.y, paused.y, accuracy: 1)
        desktop.beginIdleTravelForTests(right: true, running: true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertFalse(desktop.isTravelingForTests)
        XCTAssertEqual(overlay.frame.origin.x, paused.x, accuracy: 1)
        desktop.setChatting(false)
        XCTAssertFalse(desktop.isChattingForTests)
    }

    @MainActor
    func testChattingWaitingDoesNotCoverPetAIOrDrag() throws {
        let pet = try liveDesktop()
        defer { pet.setFocusHidden(true) }
        pet.setReduceMotionForTests(false)
        pet.setChatting(true)
        XCTAssertEqual(try XCTUnwrap(pet.overlayPanel).playingStateNameForTests, "waiting")
        pet.send(.petted)
        XCTAssertEqual(pet.arbiterStateForTests, .reaction(.happy))
        XCTAssertEqual(try XCTUnwrap(pet.overlayPanel).playingStateNameForTests, "jumping")

        let thinking = try liveDesktop()
        defer { thinking.setFocusHidden(true) }
        thinking.setReduceMotionForTests(false)
        thinking.setChatting(true)
        thinking.send(.aiPhaseChanged(interactionID: UUID(), phase: .thinking))
        XCTAssertEqual(thinking.arbiterStateForTests, .ai(.thinking))
        XCTAssertEqual(try XCTUnwrap(thinking.overlayPanel).playingStateNameForTests, "review")

        let drag = try liveDesktop()
        defer { drag.setFocusHidden(true) }
        drag.setReduceMotionForTests(false)
        drag.setChatting(true)
        drag.send(.dragBegan)
        XCTAssertEqual(drag.arbiterStateForTests, .dragging)
        XCTAssertEqual(try XCTUnwrap(drag.overlayPanel).playingStateNameForTests, "drag")
    }

    @MainActor
    func testChattingLeavesCompanionGuitarAndKeepsWaitingAnimating() throws {
        let desktop = try liveDesktop()
        defer { desktop.setFocusHidden(true) }
        desktop.setReduceMotionForTests(false)
        desktop.previewPose("play_guitar")
        let overlay = try XCTUnwrap(desktop.overlayPanel)
        XCTAssertEqual(overlay.playingStateNameForTests, "play_guitar")
        desktop.setChatting(true)
        XCTAssertEqual(desktop.heldPoseNameForTests, "waiting")
        XCTAssertEqual(overlay.playingStateNameForTests, "waiting")
        XCTAssertTrue(overlay.isSpritePlayingForTests)
        overlay.setPlayingForTests(false)
        XCTAssertFalse(overlay.isSpritePlayingForTests)
        overlay.keepAnimating()
        XCTAssertTrue(overlay.isSpritePlayingForTests)
        XCTAssertEqual(overlay.playingStateNameForTests, "waiting")
    }

    @MainActor
    func testPosePreviewLocksNamedClipAndWalkStartsTravel() throws {
        let desktop = try liveDesktop()
        defer { desktop.setFocusHidden(true) }
        desktop.setReduceMotionForTests(false)
        XCTAssertTrue(desktop.previewablePoses.contains(where: { $0.id == "watch_tv" && $0.title == "看电视" }))
        XCTAssertTrue(desktop.previewablePoses.contains(where: { $0.id == "walk_left" && $0.title == "向左走" }))
        desktop.previewPose("watch_tv")
        XCTAssertEqual(desktop.previewingPoseId, "watch_tv")
        XCTAssertEqual(desktop.heldPoseNameForTests, "watch_tv")
        XCTAssertFalse(desktop.isTravelingForTests)
        desktop.previewPose("walk_left")
        XCTAssertEqual(desktop.previewingPoseId, "walk_left")
        XCTAssertTrue(desktop.isTravelingForTests)
        let walkBudget = try XCTUnwrap(desktop.gaitBudgetForTests)
        XCTAssertTrue(
            NSScreen.screens.contains {
                abs(BocchiLoopTable.travelBudget(running: false, screenWidth: $0.visibleFrame.width) - walkBudget) < 0.5
            },
            "walk budget should be one third of the visible screen width"
        )
        desktop.previewPose("run_left")
        let runBudget = try XCTUnwrap(desktop.gaitBudgetForTests)
        XCTAssertTrue(
            NSScreen.screens.contains {
                abs(BocchiLoopTable.travelBudget(running: true, screenWidth: $0.visibleFrame.width) - runBudget) < 0.5
            },
            "run budget should be two thirds of the visible screen width"
        )
        desktop.previewPose("watch_tv")
        XCTAssertEqual(desktop.previewingPoseId, "watch_tv")
        XCTAssertFalse(desktop.isTravelingForTests)
        desktop.stopPosePreview()
        XCTAssertNil(desktop.previewingPoseId)
        XCTAssertNil(desktop.heldPoseNameForTests)
        XCTAssertFalse(desktop.isTravelingForTests)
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

    @MainActor
    func testBrowserAndDesktopActivityIgnoreStaleWorkSignal() {
        XCTAssertEqual(PetDesktopController.activity(signal: .working, bundleID: "com.apple.Safari"), .working)
        XCTAssertEqual(PetDesktopController.activity(signal: .watchingVideo, bundleID: "com.apple.Safari"), .video)
        XCTAssertEqual(PetDesktopController.activity(signal: nil, bundleID: "com.apple.Safari"), .browsing)
        XCTAssertEqual(PetDesktopController.activity(signal: .working, bundleID: "com.electron.lark"), .working)
        XCTAssertEqual(PetDesktopController.activity(signal: .working, bundleID: "com.apple.finder"), .none)
        XCTAssertEqual(PetDesktopController.activity(signal: .working, bundleID: nil), .none)
    }

    @MainActor
    func testCodingAppsAndBrowserWorkMapToReviewNotPhone() throws {
        let noon = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 15))!
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let desktop = PetDesktopController(defaults: defaults)

        for id in ["com.google.antigravity", "com.anysphere.sand", "com.electron.lark", "com.jetbrains.intellij"] {
            XCTAssertEqual(PetDesktopController.activity(signal: nil, bundleID: id), .working, id)
            XCTAssertEqual(
                desktop.poseNameAfterForegroundForTests(bundleID: id, signal: nil, idleSeconds: 0, now: noon),
                "review",
                id
            )
        }
        XCTAssertEqual(PetDesktopController.activity(signal: .working, bundleID: "com.apple.Safari"), .working)
        XCTAssertEqual(
            desktop.poseNameAfterForegroundForTests(bundleID: "com.apple.Safari", signal: .working,
                                                    idleSeconds: 0, now: noon),
            "review"
        )
        XCTAssertEqual(
            desktop.poseNameAfterForegroundForTests(bundleID: "com.apple.Safari", signal: nil,
                                                    idleSeconds: 0, now: noon),
            "play_phone"
        )
    }

    @MainActor
    func testLateNightAwaySkipsIdleWalkTravel() throws {
        let late = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 23, minute: 40))!
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let desktop = PetDesktopController(defaults: defaults)
        XCTAssertEqual(
            desktop.poseNameAfterForegroundForTests(bundleID: nil, signal: nil, idleSeconds: 300, now: late,
                                                    idleBehavior: .walking(right: true)),
            "waiting"
        )
        XCTAssertNil(PetDesktopController.travelIntent(
            state: .idle(.walking(right: true)),
            pose: PetPose.named("waiting"),
            blocksTravel: false
        ))
        XCTAssertNotNil(PetDesktopController.travelIntent(
            state: .idle(.walking(right: true)),
            pose: PetPose(action: .walk, facingRight: true),
            blocksTravel: false
        ))
    }

    @MainActor
    func testBrowserToFinderDropsPhoneEvenWithStaleIdleSeconds() throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let desktop = PetDesktopController(defaults: defaults)
        let noon = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 15))!
        XCTAssertEqual(
            desktop.poseNameAfterForegroundForTests(bundleID: "com.apple.Safari", signal: nil,
                                                    idleSeconds: 90, now: noon,
                                                    idleBehavior: .walking(right: true)),
            "play_phone"
        )
        XCTAssertEqual(desktop.lastActivityForTests, .browsing)
        XCTAssertEqual(
            desktop.poseNameAfterForegroundForTests(bundleID: "com.apple.finder", signal: nil,
                                                    idleSeconds: 90, now: noon,
                                                    idleBehavior: .walking(right: true)),
            "idle"
        )
        XCTAssertEqual(desktop.lastActivityForTests, .none)
        if case .idle(.breathing) = desktop.arbiterStateForTests {} else {
            XCTFail("Finder should reset walking to breathing, got \(desktop.arbiterStateForTests)")
        }
        XCTAssertEqual(
            desktop.poseNameAfterForegroundForTests(bundleID: nil, signal: nil,
                                                    idleSeconds: 90, now: noon),
            "idle"
        )
    }

    @MainActor
    func testDaydreamOnlyLocksFiniteClipsAndClearsOnDrag() throws {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let desktop = PetDesktopController(defaults: defaults)

        desktop.lockFidgetForTests(name: "waiting")
        XCTAssertFalse(desktop.holdingFidgetForTests)
        XCTAssertNil(desktop.heldPoseNameForTests)

        desktop.lockFidgetForTests(name: "eat")
        XCTAssertTrue(desktop.holdingFidgetForTests)
        XCTAssertEqual(desktop.heldPoseNameForTests, "eat")
        XCTAssertTrue(desktop.heldPoseIsDistantForTests)

        desktop.send(.dragBegan)
        XCTAssertFalse(desktop.holdingFidgetForTests)
        XCTAssertNil(desktop.heldPoseNameForTests)

        desktop.setReduceMotionForTests(true)
        desktop.lockFidgetForTests(name: "play_phone")
        XCTAssertTrue(desktop.holdingFidgetForTests)
        XCTAssertEqual(desktop.heldPoseNameForTests, "play_phone")
        XCTAssertFalse(desktop.heldPoseIsDistantForTests)
        desktop.send(.dragBegan)
        desktop.setReduceMotionForTests(false)

        desktop.lockFidgetForTests(name: "play_phone")
        XCTAssertTrue(desktop.holdingFidgetForTests)
        XCTAssertTrue(desktop.heldPoseIsDistantForTests)
        desktop.setReduceMotionForTests(true)
        XCTAssertTrue(desktop.holdingFidgetForTests)
        XCTAssertEqual(desktop.heldPoseNameForTests, "play_phone")
        XCTAssertFalse(desktop.heldPoseIsDistantForTests)
        desktop.expireFidgetHoldForTests()
        XCTAssertFalse(desktop.holdingFidgetForTests)
        XCTAssertNil(desktop.heldPoseNameForTests)
    }

    @MainActor
    private func liveDesktop() throws -> PetDesktopController {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let desktop = PetDesktopController(defaults: defaults)
        desktop.start()
        return desktop
    }

    @MainActor
    private func waitUntil(originOf desktop: PetDesktopController,
                           file: StaticString = #filePath, line: UInt = #line,
                           predicate: (CGPoint) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            if let origin = desktop.overlayPanel?.frame.origin, predicate(origin) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("pet origin \(String(describing: desktop.overlayPanel?.frame.origin)) did not match in time",
                file: file, line: line)
    }

    @MainActor
    func testTransparentPaddingPassesThroughHitTest() {
        let panel = PetOverlayPanel()
        panel.play(.idle, immediate: true)
        guard let view = panel.contentView else {
            return XCTFail("missing contentView")
        }
        // Top corners of the 256x256 frame are transparent padding around Bocchi
        XCTAssertNil(view.hitTest(NSPoint(x: 4, y: view.bounds.height - 4)))
        XCTAssertNil(view.hitTest(NSPoint(x: view.bounds.width - 4, y: view.bounds.height - 4)))
        // Center body area should hit the character
        XCTAssertNotNil(view.hitTest(NSPoint(x: view.bounds.midX, y: view.bounds.midY)))

        // Flipped facingRight should still pass through corners and hit body
        panel.play(.walk, facingRight: true, immediate: true)
        XCTAssertNil(view.hitTest(NSPoint(x: 4, y: view.bounds.height - 4)))
        XCTAssertNotNil(view.hitTest(NSPoint(x: view.bounds.midX, y: view.bounds.midY)))
    }
}
