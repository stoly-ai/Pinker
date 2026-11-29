import XCTest
@testable import PixelPet

final class PetPoseDirectorTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    func testSeventeenTriggersMapOntoNamedClips() {
        let director = PetPoseDirector(random: { 0.9 }, firstSoloAfter: 3)
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 0, activity: .none, now: day(15)).stateName, "idle")
        XCTAssertEqual(director.pose(state: .idle(.walking(right: true)), idleSeconds: 0, activity: .none, now: day(15)).action, .walk)
        XCTAssertTrue(director.pose(state: .idle(.walking(right: true)), idleSeconds: 0, activity: .none, now: day(15)).facingRight)
        XCTAssertEqual(director.pose(state: .idle(.running(right: false)), idleSeconds: 0, activity: .none, now: day(15)).stateName, "run_left")
        XCTAssertEqual(director.pose(state: .idle(.running(right: true)), idleSeconds: 0, activity: .none, now: day(15)).stateName, "run_right")
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 160, activity: .none, now: day(15)).stateName, "waiting")
        XCTAssertEqual(director.pose(state: .ai(.listening), idleSeconds: 0, activity: .none, now: day(15)).stateName, "waiting")
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 90, activity: .browsing, now: day(15)).stateName, "play_phone")
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 0, activity: .none, now: day(12)).stateName, "idle")
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 0, activity: .gaming, now: day(15)).stateName, "play_game")
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 5 * 60, activity: .none, now: day(15)).stateName, "play_game")
        XCTAssertEqual(director.pose(state: .reaction(.wave), idleSeconds: 0, activity: .none, now: day(15)).stateName, "waving")
        XCTAssertEqual(director.pose(state: .ai(.speaking), idleSeconds: 0, activity: .none, now: day(15)).stateName, "waving")
        XCTAssertEqual(director.pose(state: .reaction(.happy), idleSeconds: 0, activity: .none, now: day(15)).stateName, "jumping")
        XCTAssertEqual(director.pose(state: .dragging, idleSeconds: 0, activity: .none, now: day(15)).stateName, "drag")
        XCTAssertEqual(director.pose(state: .context(.working), idleSeconds: 0, activity: .working, now: day(15)).action, .work)
        XCTAssertEqual(director.pose(state: .context(.working), idleSeconds: 0, activity: .working, now: day(15)).stateName, "review")
        XCTAssertEqual(director.pose(state: .ai(.speaking), idleSeconds: 0, activity: .none, now: day(15)).action, .talk)
        XCTAssertEqual(director.pose(state: .idle(.running(right: true)), idleSeconds: 0, activity: .none, now: day(15)).action, .walk)
        XCTAssertEqual(director.pose(state: .ai(.thinking), idleSeconds: 0, activity: .none, now: day(15)).stateName, "review")
        XCTAssertEqual(director.pose(state: .ai(.runningTool), idleSeconds: 0, activity: .none, now: day(15)).stateName, "review")
        XCTAssertEqual(director.pose(state: .context(.watchingVideo), idleSeconds: 0, activity: .video, now: day(15)).stateName, "watch_tv")
        XCTAssertEqual(director.pose(state: .reaction(.surprised), idleSeconds: 0, activity: .none, now: day(15)).stateName, "failed")
        XCTAssertEqual(director.pose(state: .sideHide(.left), idleSeconds: 0, activity: .none, now: day(15)).stateName, "idle")
        XCTAssertEqual(director.pose(state: .idle(.breathing), idleSeconds: 0, activity: .none, now: day(23, minute: 40)).stateName, "waiting")
    }

    func testMusicRotatesLightStrumThenInsertsOneGuitarSolo() {
        var director = PetPoseDirector(random: { 0.0 }, firstSoloAfter: 3)
        XCTAssertEqual(director.musicPose.stateName, "strumming_guitar")
        XCTAssertEqual(director.tickMusic().stateName, "strumming_guitar")
        XCTAssertEqual(director.tickMusic().stateName, "strumming_guitar_2")
        XCTAssertEqual(director.tickMusic().stateName, "play_guitar")
        XCTAssertEqual(director.pose(state: .context(.listeningToMusic), idleSeconds: 0, activity: .music, now: day(15)).stateName,
                       "play_guitar")
        XCTAssertEqual(director.tickMusic().stateName, "strumming_guitar")
    }

    func testMusicSessionKeepsSoloForOneIntervalAcrossAmbientPolls() {
        var session = MusicRotation()
        var director = PetPoseDirector(random: { 0 }, firstSoloAfter: 3)
        var pose = director.musicPose.stateName
        func poll(_ now: TimeInterval, listening: Bool = true) {
            switch session.setListening(listening, now: now) {
            case .entered, .exited: director.resetMusic()
            case .unchanged: break
            }
            if session.advance(now: now) { pose = director.tickMusic().stateName }
            else { pose = director.musicPose.stateName }
        }

        poll(0)
        XCTAssertEqual(pose, "strumming_guitar")
        poll(1)
        poll(2.9)
        XCTAssertEqual(pose, "strumming_guitar")
        XCTAssertEqual(session.deadline, 3)

        poll(3)
        XCTAssertEqual(pose, "strumming_guitar")
        poll(5)
        XCTAssertEqual(session.deadline, 6)
        poll(6)
        XCTAssertEqual(pose, "strumming_guitar_2")
        poll(9)
        XCTAssertEqual(pose, "play_guitar")
        poll(10)
        poll(11.9)
        XCTAssertEqual(pose, "play_guitar")
        poll(12)
        XCTAssertEqual(pose, "strumming_guitar")

        poll(13, listening: false)
        XCTAssertFalse(session.isListening)
        XCTAssertEqual(director.musicPose.stateName, "strumming_guitar")
        poll(14)
        XCTAssertEqual(session.deadline, 17)
    }

    func testDaydreamFidgetCanEatOrStrum() {
        let eat = PetPoseDirector(random: { 0.01 })
        XCTAssertEqual(eat.pose(state: .idle(.daydreaming), idleSeconds: 10, activity: .none, now: day(15)).stateName, "eat")
        let guitar = PetPoseDirector(random: { 0.10 })
        XCTAssertEqual(guitar.pose(state: .idle(.daydreaming), idleSeconds: 10, activity: .none, now: day(15)).stateName, "play_guitar")
        let strum = PetPoseDirector(random: { 0.4 })
        XCTAssertEqual(strum.pose(state: .idle(.daydreaming), idleSeconds: 10, activity: .none, now: day(15)).stateName, "strumming_guitar")
    }

    func testSummonHitRequiresFinderDesktopAndRejectsWindowsOrIcons() {
        let finder = DesktopSummonProbe.finderBundle
        let windows: [[String: Any]] = [[
            kCGWindowLayer as String: 0,
            kCGWindowOwnerPID as String: pid_t(9),
            kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 200.0, "Height": 200.0]
        ]]
        XCTAssertFalse(DesktopSummonProbe.allowsSummon(
            enabled: true, petVisible: true, frontmostBundle: finder, ownPID: 1, quartzPoint: CGPoint(x: 10, y: 10),
            windows: windows, axRole: "AXList"))
        XCTAssertFalse(DesktopSummonProbe.allowsSummon(
            enabled: true, petVisible: true, frontmostBundle: finder, ownPID: 1, quartzPoint: CGPoint(x: 400, y: 400),
            windows: windows, axRole: "AXIcon"))
        XCTAssertFalse(DesktopSummonProbe.allowsSummon(
            enabled: true, petVisible: true, frontmostBundle: "com.apple.Safari", ownPID: 1, quartzPoint: CGPoint(x: 400, y: 400),
            windows: windows, axRole: "AXList"))
        XCTAssertFalse(DesktopSummonProbe.allowsSummon(
            enabled: false, petVisible: true, frontmostBundle: finder, ownPID: 1, quartzPoint: CGPoint(x: 400, y: 400),
            windows: windows, axRole: "AXList"))
        XCTAssertFalse(DesktopSummonProbe.allowsSummon(
            enabled: true, petVisible: false, frontmostBundle: finder, ownPID: 1, quartzPoint: CGPoint(x: 400, y: 400),
            windows: windows, axRole: "AXList"))
        XCTAssertFalse(DesktopSummonProbe.allowsSummon(
            enabled: true, petVisible: true, frontmostBundle: finder, ownPID: 1, quartzPoint: CGPoint(x: 400, y: 400),
            windows: windows, axRole: nil))
        XCTAssertTrue(DesktopSummonProbe.allowsSummon(
            enabled: true, petVisible: true, frontmostBundle: finder, ownPID: 1, quartzPoint: CGPoint(x: 400, y: 400),
            windows: windows, axRole: "AXList"))
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let upper = CGRect(x: 0, y: 900, width: 1440, height: 800)
        XCTAssertEqual(DesktopSummonProbe.quartzPoint(from: CGPoint(x: 10, y: 20), primary: primary),
                       CGPoint(x: 10, y: 880))
        XCTAssertEqual(DesktopSummonProbe.quartzPoint(from: CGPoint(x: 100, y: 1000), primary: primary),
                       CGPoint(x: 100, y: -100))
        XCTAssertEqual(DesktopSummonProbe.screen(containing: CGPoint(x: 100, y: 1000), screens: [primary, upper]), upper)
        XCTAssertNil(DesktopSummonProbe.screen(containing: CGPoint(x: -50, y: 10), screens: [primary, upper]))
    }

    @MainActor
    func testSummonMonitorOnlyFiresOnSafeDesktopDoubleClick() {
        var points: [CGPoint] = []
        let monitor = DesktopSummonMonitor(
            enabled: { true },
            petVisible: { true },
            frontmostBundle: { DesktopSummonProbe.finderBundle },
            windows: { [] },
            axRole: { _ in "AXList" },
            screens: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] },
            ownPID: 1,
            onSummon: { points.append($0) }
        )
        monitor.handle(clickCount: 1, cocoaPoint: CGPoint(x: 80, y: 40))
        XCTAssertTrue(points.isEmpty)
        monitor.handle(clickCount: 2, cocoaPoint: CGPoint(x: 80, y: 40))
        XCTAssertEqual(points, [CGPoint(x: 80, y: 40)])
    }

    @MainActor
    func testChatFailurePlaysFailedHookAndSkipsSpeaking() async {
        let chat = ChatTurnController { _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: URLError(.timedOut))
            }
        }
        var failed = false
        var phases: [PetAIPhase] = []
        chat.speakingHold = .zero
        chat.onFailure = { failed = true }
        chat.send = { event in
            if case .aiPhaseChanged(_, let phase) = event { phases.append(phase) }
        }
        chat.submit("你好")
        await chat.waitUntilIdle()
        XCTAssertTrue(failed)
        XCTAssertEqual(phases, [.thinking])
    }

    @MainActor
    func testSuccessfulReplyHoldsSpeakingBeforeEnding() async {
        let chat = ChatTurnController { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield(.text("好。"))
                continuation.finish()
            }
        }
        chat.speakingHold = .milliseconds(40)
        var events: [PetStateEvent] = []
        chat.send = { events.append($0) }
        chat.submit("你好")
        await chat.waitUntilIdle()
        let phases = events.compactMap { event -> PetAIPhase? in
            if case .aiPhaseChanged(_, let phase) = event { return phase }
            return nil
        }
        XCTAssertEqual(phases, [.thinking, .speaking])
        XCTAssertTrue(events.contains { if case .aiInteractionEnded = $0 { return true } else { return false } })
    }

    private func day(_ hour: Int, minute: Int = 0) -> Date {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 3
        parts.day = 4
        parts.hour = hour
        parts.minute = minute
        return calendar.date(from: parts)!
    }
}
