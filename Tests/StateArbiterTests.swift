import XCTest
@testable import PixelPet

final class StateArbiterTests: XCTestCase {
    private final class TestClock {
        var time: TimeInterval = 0
    }

    func testP0CountsIndependentAndRepeatedPauseReasonsAndFreezesTimers() {
        let clock = TestClock()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { 0.5 })
        arbiter.handle(.sideHide(edge: .right))
        clock.time = 60
        arbiter.handle(.systemPauseChanged(reason: .screenLock, isPaused: true))
        arbiter.handle(.systemPauseChanged(reason: .screenLock, isPaused: true))
        arbiter.handle(.systemPauseChanged(reason: .focusHidden, isPaused: true))
        XCTAssertEqual(arbiter.state, .hidden)
        XCTAssertNil(arbiter.secondsUntilUpdate)

        clock.time = 300
        arbiter.handle(.systemPauseChanged(reason: .screenLock, isPaused: false))
        arbiter.handle(.systemPauseChanged(reason: .focusHidden, isPaused: false))
        arbiter.handle(.systemPauseChanged(reason: .displaySleep, isPaused: false))
        XCTAssertEqual(arbiter.state, .hidden)
        arbiter.handle(.systemPauseChanged(reason: .screenLock, isPaused: false))
        XCTAssertEqual(arbiter.state, .sideHide(.right))
        XCTAssertEqual(arbiter.secondsUntilUpdate, 210)

        clock.time = 510
        arbiter.update()
        XCTAssertEqual(arbiter.state, .sidePeek(.right))
    }

    func testP1CapturesFirstInterruptedStateAndIgnoresStaleEnding() {
        let clock = TestClock()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { 0.5 })
        arbiter.handle(.sideHide(edge: .left))
        let incoming = UUID()
        let next = UUID()
        arbiter.handle(.aiPhaseChanged(interactionID: incoming, phase: .listening))
        arbiter.handle(.aiPhaseChanged(interactionID: incoming, phase: .thinking))
        arbiter.handle(.tapped)
        arbiter.handle(.aiPhaseChanged(interactionID: next, phase: .speaking))
        arbiter.handle(.aiPhaseChanged(interactionID: incoming, phase: .runningTool))
        arbiter.handle(.aiInteractionEnded(interactionID: incoming))
        XCTAssertEqual(arbiter.state, .ai(.speaking))
        arbiter.handle(.systemPauseChanged(reason: .screenSaver, isPaused: true))

        clock.time = 320
        arbiter.handle(.aiInteractionEnded(interactionID: next))
        XCTAssertEqual(arbiter.state, .hidden)
        arbiter.handle(.systemPauseChanged(reason: .screenSaver, isPaused: false))
        XCTAssertEqual(arbiter.state, .sideHide(.left))
        XCTAssertEqual(arbiter.secondsUntilUpdate, 270)
        arbiter.handle(.aiPhaseChanged(interactionID: next, phase: .thinking))
        XCTAssertEqual(arbiter.state, .sideHide(.left))
    }

    func testFirstAIInteractionCannotResumeAfterFortyCompletedInteractions() {
        var arbiter = PetStateArbiter(now: { 0 }, random: { 0.25 })
        let firstID = UUID()
        let interactions = [firstID] + (1..<40).map { _ in UUID() }
        let idle = arbiter.state
        for id in interactions {
            arbiter.handle(.aiPhaseChanged(interactionID: id, phase: .thinking))
            XCTAssertEqual(arbiter.state, .ai(.thinking))
            arbiter.handle(.aiInteractionEnded(interactionID: id))
        }

        arbiter.handle(.aiPhaseChanged(interactionID: firstID, phase: .speaking))
        XCTAssertEqual(arbiter.state, idle)
        arbiter.handle(.tapped)
        XCTAssertEqual(arbiter.state, .reaction(.wave))
        arbiter.handle(.dragBegan)
        XCTAssertEqual(arbiter.state, .dragging)
        let point = CGPoint(x: 90, y: 120)
        arbiter.handle(.dragged(screenLocation: point))
        XCTAssertEqual(arbiter.dragLocation, point)
        arbiter.handle(.dragEnded(screenLocation: point))
        XCTAssertEqual(arbiter.state, .reaction(.landed))
    }

    func testRecoverPositionWhileFocusHiddenClearsUnderlyingDockState() {
        var arbiter = PetStateArbiter(now: { 0 }, random: { 0.5 })
        arbiter.handle(.sideHide(edge: .right))
        arbiter.handle(.systemPauseChanged(reason: .focusHidden, isPaused: true))
        arbiter.handle(.returnToDesktop)
        XCTAssertEqual(arbiter.state, .hidden)
        arbiter.handle(.systemPauseChanged(reason: .focusHidden, isPaused: false))
        XCTAssertEqual(arbiter.state, .reaction(.returned))
    }

    func testP3RequiresTwentySecondsToEnterFiveToExitAndCoalescesSignals() {
        let clock = TestClock()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { 0.75 })
        arbiter.handle(.contextChanged(.working))
        clock.time = 19.9
        arbiter.update()
        XCTAssertEqual(arbiter.state.priority, .idle)
        arbiter.handle(.contextChanged(.working))
        clock.time = 20
        arbiter.update()
        XCTAssertEqual(arbiter.state, .context(.working))

        arbiter.handle(.contextChanged(nil))
        clock.time = 24.9
        arbiter.update()
        XCTAssertEqual(arbiter.state, .context(.working))
        arbiter.handle(.contextChanged(.working))
        clock.time = 25
        arbiter.update()
        XCTAssertEqual(arbiter.state, .context(.working))

        arbiter.handle(.contextChanged(nil))
        clock.time = 30
        arbiter.update()
        XCTAssertEqual(arbiter.state.priority, .idle)
    }

    func testP2DragDefeatsContextAndReturnsAfterLanding() {
        let clock = TestClock()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { 0.5 })
        arbiter.handle(.contextChanged(.listeningToMusic))
        clock.time = 20
        arbiter.update()
        arbiter.handle(.dragBegan)
        arbiter.handle(.petted)
        XCTAssertEqual(arbiter.state, .dragging)
        let point = CGPoint(x: -100, y: 330)
        arbiter.handle(.dragged(screenLocation: point))
        XCTAssertEqual(arbiter.dragLocation, point)
        arbiter.handle(.dragEnded(screenLocation: point))
        XCTAssertEqual(arbiter.state, .reaction(.landed))
        clock.time = 21
        arbiter.update()
        XCTAssertEqual(arbiter.state, .context(.listeningToMusic))
        arbiter.handle(.displaysChanged)
        XCTAssertEqual(arbiter.displayRevision, 1)
    }

    func testDocksPeeksThenRetreatsAndClickReturnsToDesktop() {
        let clock = TestClock()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { 0 })
        arbiter.handle(.sideHide(edge: .left))
        clock.time = 179
        arbiter.update()
        XCTAssertEqual(arbiter.state, .sideHide(.left))
        clock.time = 180
        arbiter.update()
        XCTAssertEqual(arbiter.state, .sidePeek(.left))
        clock.time = 183
        arbiter.update()
        XCTAssertEqual(arbiter.state, .sideHide(.left))
        arbiter.handle(.sidePeek)
        arbiter.handle(.sidePeekEnded)
        XCTAssertEqual(arbiter.state, .sideHide(.left))
        arbiter.handle(.tapped)
        XCTAssertEqual(arbiter.state, .reaction(.returned))
    }

    func testStableContextCanTriggerPeekBeforeRandomDeadline() {
        let clock = TestClock()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { 0.5 })
        arbiter.handle(.sideHide(edge: .right))
        arbiter.handle(.contextChanged(.watchingVideo))
        clock.time = 20
        arbiter.update()
        XCTAssertEqual(arbiter.state, .sidePeek(.right))
        arbiter.handle(.returnToDesktop)
        clock.time = 21
        arbiter.update()
        XCTAssertEqual(arbiter.state, .context(.watchingVideo))
    }

    func testP4RollsForWalkAndReturnsToBreathingThenDaydreams() {
        let clock = TestClock()
        var values = [0.0, 0.1, 0.2, 0.5, 0.0, 0.0, 0.5].makeIterator()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { values.next() ?? 0 })
        XCTAssertEqual(arbiter.state, .idle(.breathing))
        clock.time = 10
        arbiter.update()
        XCTAssertEqual(arbiter.state, .idle(.walking(right: true)))
        clock.time = 12
        arbiter.update()
        XCTAssertEqual(arbiter.state, .idle(.breathing))
        clock.time = 22
        arbiter.update()
        XCTAssertEqual(arbiter.state, .idle(.daydreaming))
    }

    func testP4IdleMovementUsesIndependentRunFramesAboutAQuarterOfTheTime() {
        let clock = TestClock()
        var values = [0.0, 0.1, 0.2, 0.1, 0.0].makeIterator()
        var arbiter = PetStateArbiter(now: { clock.time }, random: { values.next() ?? 0 })
        clock.time = 10
        arbiter.update()
        XCTAssertEqual(arbiter.state, .idle(.running(right: true)))
    }
}
