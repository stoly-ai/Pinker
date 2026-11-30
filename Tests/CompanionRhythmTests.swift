import XCTest
@testable import PixelPet

final class CompanionRhythmTests: XCTestCase {

    func testRestWeightsSumToOneHundred() {
        XCTAssertEqual(CompanionActivityCadence.totalWeight(CompanionActivityCadence.restBaseWeights), 100)
        for activity: CompanionActivity in [.video, .gaming, .working, .browsing, .music] {
            let adjusted = CompanionActivityCadence.adjustedRestWeights(excluding: activity)
            XCTAssertEqual(CompanionActivityCadence.totalWeight(adjusted), 100,
                           "weights must stay 100% for \(activity)")
        }
    }

    func testAvoidedScenePoseWeightMovesToIdle() {
        let adjusted = CompanionActivityCadence.adjustedRestWeights(excluding: .video)
        XCTAssertNil(adjusted["watch_tv"])
        XCTAssertEqual(adjusted["idle"], 55)
        let music = CompanionActivityCadence.adjustedRestWeights(excluding: .music)
        XCTAssertNil(music["strumming_guitar"])
        XCTAssertNil(music["strumming_guitar_2"])
        XCTAssertNil(music["play_guitar"])
        XCTAssertEqual(music["idle"], 58)
    }

    func testRestTableExcludesTravelAndDrag() {
        let keys = Set(CompanionActivityCadence.restBaseWeights.keys)
        XCTAssertTrue(CompanionActivityCadence.forbiddenRestPoses.isDisjoint(with: keys))
    }

    func testMusicSwitchIntervalUsesSixtyToOneTwentySeconds() {
        var rolls = [0.0, 0.5, 1.0].makeIterator()
        let clock = FixedDateClock(start: Date(timeIntervalSince1970: 1_000_000))
        var cadence = CompanionActivityCadence(random: { rolls.next() ?? 0 }, now: { clock.now })
        cadence.adopt(contextActivity: .music)
        XCTAssertEqual(cadence.nextWakeDelay(now: clock.now) ?? 0, 60, accuracy: 0.001)
        clock.advance(by: 60)
        XCTAssertTrue(cadence.consumeMusicSwitch(at: clock.now))
        let next = cadence.nextWakeDelay(now: clock.now) ?? 0
        XCTAssertEqual(next, 90, accuracy: 0.001)
        clock.advance(by: 90)
        XCTAssertTrue(cadence.consumeMusicSwitch(at: clock.now))
        XCTAssertEqual(cadence.nextWakeDelay(now: clock.now) ?? 0, 120, accuracy: 0.001)
    }

    func testSameActivitySwitchDoesNotResetAccompanyTimer() {
        let clock = FixedDateClock(start: Date(timeIntervalSince1970: 2_000_000))
        var cadence = CompanionActivityCadence(random: { 0.1 }, now: { clock.now })
        cadence.adopt(contextActivity: .working)
        clock.advance(by: 5 * 60)
        cadence.adopt(contextActivity: .working)
        XCTAssertEqual(cadence.phase, .accompany)
        clock.advance(by: 5 * 60 + 1)
        XCTAssertEqual(cadence.tick(contextActivity: .working), .requestSceneOutro)
    }

    func testTenMinuteAccompanyThenRestThenResume() {
        let clock = FixedDateClock(start: Date(timeIntervalSince1970: 3_000_000))
        var cadence = CompanionActivityCadence(random: { 0 }, now: { clock.now })
        cadence.adopt(contextActivity: .gaming)
        XCTAssertTrue(cadence.sustainSceneLoop())
        clock.advance(by: CompanionActivityCadence.accompanyDuration)
        XCTAssertEqual(cadence.tick(contextActivity: .gaming), .requestSceneOutro)
        XCTAssertFalse(cadence.sustainSceneLoop())
        cadence.sceneOutroFinished(sceneName: "play_game")
        XCTAssertEqual(cadence.phase, .rest)
        XCTAssertNotNil(cadence.forcedPoseName())
        clock.advance(by: CompanionActivityCadence.restDuration)
        XCTAssertEqual(cadence.tick(contextActivity: .gaming), .resumeAccompany)
        XCTAssertTrue(cadence.sustainSceneLoop())
    }

    func testContextChangeClearsCadence() {
        let clock = FixedDateClock(start: Date(timeIntervalSince1970: 4_000_000))
        var cadence = CompanionActivityCadence(random: { 0 }, now: { clock.now })
        cadence.adopt(contextActivity: .browsing)
        clock.advance(by: 60)
        cadence.adopt(contextActivity: .none)
        cadence.resetAll()
        XCTAssertNil(cadence.boundActivity)
        XCTAssertEqual(cadence.phase, .accompany)
        XCTAssertFalse(cadence.sustainSceneLoop())
    }

    func testCompanionPlaybackOptionsUseUntilToldWithoutTimedCap() {
        for pose in CompanionActivityCadence.scenePoseNames {
            let opts = PetClipPlaybackOptions.forState(pose, companionSustain: true, restPeriod: false)
            XCTAssertEqual(opts.loopMode, .untilTold)
            XCTAssertNil(opts.timedLoopSeconds)
        }
        XCTAssertEqual(PetClipPlaybackOptions.forState("eat", companionSustain: false, restPeriod: false).timedLoopSeconds, 8)
        XCTAssertEqual(PetClipPlaybackOptions.forState("eat", companionSustain: false, restPeriod: true).timedLoopSeconds, nil)
    }

    func testDesktopCheerJumpUnaffectedByCompanionOptions() {
        XCTAssertTrue(PetPoseDirector.shouldCheerJump(after: "play_game", roll: 0))
        XCTAssertFalse(PetPoseDirector.shouldCheerJump(after: "play_game", roll: 0.9))
    }

    func testCompanionUntilToldFinishesOutroAfterRequestFinish() throws {
        let pack = try PetPackLoader.bundled()
        let tv = try XCTUnwrap(pack.stateClips["watch_tv"])
        var seq = PetClipSequencer(from: nil, to: tv, immediate: false, mode: .untilTold)
        var guardCount = 0
        while !seq.looping, guardCount < 50 { _ = seq.advance(); guardCount += 1 }
        for _ in 0..<tv.loop.count * 2 { _ = seq.advance() }
        XCTAssertFalse(seq.isFinished)
        seq.requestFinish()
        guardCount = 0
        while !seq.isFinished, guardCount < 5000 {
            _ = seq.advance()
            guardCount += 1
        }
        XCTAssertTrue(seq.isFinished)
        XCTAssertFalse(tv.end.isEmpty)
    }

    func testRestMiniActionReturnsToIdleBeforeNextPick() {
        let clock = FixedDateClock(start: Date(timeIntervalSince1970: 5_000_000))
        var cadence = CompanionActivityCadence(random: { 0 }, now: { clock.now })
        cadence.adopt(contextActivity: .video)
        clock.advance(by: CompanionActivityCadence.accompanyDuration)
        XCTAssertEqual(cadence.tick(contextActivity: .video), .requestSceneOutro)
        cadence.sceneOutroFinished(sceneName: "watch_tv")
        let first = cadence.forcedPoseName(at: clock.now)
        XCTAssertNotEqual(first, "idle")
        clock.advance(by: 11)
        XCTAssertEqual(cadence.tick(contextActivity: .video), .restPoseChanged)
        XCTAssertEqual(cadence.forcedPoseName(at: clock.now), "idle")
    }

    func testCompanionMusicSwitchChangesVariant() {
        var director = PetPoseDirector()
        director.resetMusic()
        XCTAssertEqual(director.musicPose.stateName, "strumming_guitar")
        let next = director.advanceCompanionMusic()
        XCTAssertNotEqual(next.stateName, "strumming_guitar")
    }

    func testAmbientRestDoesNotOverrideDraggingOrAI() {
        var director = PetPoseDirector()
        let drag = director.pose(state: .dragging, idleSeconds: 0, activity: .none, now: Date(), ambientRestPose: "eat")
        XCTAssertEqual(drag.stateName, "drag")
        let ai = director.pose(state: .ai(.speaking), idleSeconds: 0, activity: .video, now: Date(), ambientRestPose: "eat")
        XCTAssertEqual(ai.stateName, "waving")
        let reaction = director.pose(state: .reaction(.happy), idleSeconds: 0, activity: .browsing, now: Date(),
                                     ambientRestPose: "eat")
        XCTAssertEqual(reaction.stateName, "jumping")
        let thinking = director.pose(state: .ai(.thinking), idleSeconds: 0, activity: .gaming, now: Date(),
                                     ambientRestPose: "eat")
        XCTAssertEqual(thinking.stateName, "review")
    }

    func testBrowsingAndGamingRestBlocksWalkAndRun() {
        var director = PetPoseDirector()
        for activity: CompanionActivity in [.browsing, .gaming] {
            let walk = director.pose(state: .idle(.walking(right: true)), idleSeconds: 0, activity: activity,
                                     now: Date(), ambientRestPose: "eat")
            XCTAssertEqual(walk.stateName, "eat", "rest pose must win over walk for \(activity)")
            XCTAssertNotEqual(walk.action, .walk)
            let run = director.pose(state: .idle(.running(right: false)), idleSeconds: 0, activity: activity,
                                    now: Date(), ambientRestPose: "waiting")
            XCTAssertEqual(run.stateName, "waiting", "rest pose must win over run for \(activity)")
        }
    }

    func testOnceRestPoseFallsBackToIdleWithoutClipCallback() {
        let clock = FixedDateClock(start: Date(timeIntervalSince1970: 6_000_000))
        var cadence = CompanionActivityCadence(random: { 0.99 }, now: { clock.now })
        cadence.adopt(contextActivity: .video)
        clock.advance(by: CompanionActivityCadence.accompanyDuration)
        XCTAssertEqual(cadence.tick(contextActivity: .video), .requestSceneOutro)
        cadence.sceneOutroFinished(sceneName: "watch_tv")
        XCTAssertEqual(cadence.forcedPoseName(at: clock.now), "waving")
        clock.advance(by: CompanionRestTiming.onceFallbackSeconds)
        XCTAssertEqual(cadence.tick(contextActivity: .video), .restPoseChanged)
        XCTAssertEqual(cadence.forcedPoseName(at: clock.now), "idle")
        let wait = cadence.nextWakeDelay(now: clock.now) ?? 0
        XCTAssertGreaterThanOrEqual(wait, 25)
        XCTAssertLessThanOrEqual(wait, 40)
    }

    @MainActor
    func testSamePoseKeepsLoopWhenPlaybackLimitChanges() throws {
        let pack = try PetPackLoader.bundled()
        let view = PixelSpriteLayerView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        view.install(pack)
        view.setReduceMotion(false)
        let desktop = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: 0.12)
        let companion = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: nil)
        view.play(.media, stateName: "play_phone", immediate: true, playback: desktop)
        XCTAssertTrue(view.hasTimedLoopDeadlineForTests)
        view.play(.media, stateName: "play_phone", immediate: true, playback: companion)
        XCTAssertFalse(view.hasTimedLoopDeadlineForTests)
        XCTAssertNil(view.playbackOptionsForTests.timedLoopSeconds)
        let leftover = expectation(description: "leftover desktop timer must not finish companion loop")
        leftover.isInverted = true
        view.onClipFinished = { _ in leftover.fulfill() }
        wait(for: [leftover], timeout: 0.3)
        XCTAssertFalse(view.finishRequestedForTests)
        view.onClipFinished = nil
        view.play(.media, stateName: "play_phone", immediate: true, playback: desktop)
        XCTAssertTrue(view.hasTimedLoopDeadlineForTests)
        XCTAssertEqual(view.playbackOptionsForTests.timedLoopSeconds, 0.12)
        let restored = expectation(description: "desktop timed loop requests finish")
        restored.isInverted = true
        wait(for: [restored], timeout: 0.3)
        XCTAssertTrue(view.finishRequestedForTests)
    }

    func testRestTimingBuckets() {
        XCTAssertTrue(CompanionRestTiming.isOncePose("waving"))
        XCTAssertTrue(CompanionRestTiming.isTimedMini("review"))
        let hold = CompanionRestTiming.duration(for: "idle", random: { 0.5 })
        if case .hold(let seconds) = hold {
            XCTAssertEqual(seconds, 32.5, accuracy: 0.001)
        } else {
            XCTFail("idle should hold")
        }
        let mini = CompanionRestTiming.duration(for: "eat", random: { 0.5 })
        if case .timedMini(let seconds) = mini {
            XCTAssertEqual(seconds, 10, accuracy: 0.001)
        } else {
            XCTFail("eat should be timed mini")
        }
    }
}

private final class FixedDateClock {
  private var current: Date
    init(start: Date) { current = start }
    var now: Date { current }
    func advance(by interval: TimeInterval) { current = current.addingTimeInterval(interval) }
}