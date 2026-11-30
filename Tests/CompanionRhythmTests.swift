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

    func testSequencerResumesLoopAfterFinishRequestWithoutPrefix() throws {
        let pack = try PetPackLoader.bundled()
        let phone = try XCTUnwrap(pack.stateClips["play_phone"])
        let loopFrames = Set(phone.loop)
        var seq = PetClipSequencer(from: nil, to: phone, immediate: true, mode: .untilTold)
        XCTAssertTrue(seq.looping)
        seq.requestFinish()
        var steps = 0
        while !seq.isFinishing, !seq.isFinished, steps < 80 {
            _ = seq.advance()
            steps += 1
        }
        XCTAssertTrue(seq.isFinishing || seq.isFinished)
        seq.cancelFinishAndResumeLoop()
        XCTAssertFalse(seq.isFinishRequested)
        XCTAssertFalse(seq.isFinishing)
        XCTAssertFalse(seq.isFinished)
        XCTAssertTrue(seq.looping)
        XCTAssertTrue(loopFrames.contains(try XCTUnwrap(seq.current)))
        XCTAssertTrue(seq.prefix.isEmpty)
        for _ in 0..<(phone.loop.count * 2) {
            let frame = try XCTUnwrap(seq.advance())
            XCTAssertTrue(loopFrames.contains(frame))
            XCTAssertFalse(seq.isFinished)
        }
    }

    func testSequencerResumesLoopAfterClipAlreadyFinished() throws {
        let pack = try PetPackLoader.bundled()
        let phone = try XCTUnwrap(pack.stateClips["play_phone"])
        let loopFrames = Set(phone.loop)
        var seq = PetClipSequencer(from: nil, to: phone, immediate: true, mode: .untilTold)
        seq.requestFinish()
        var steps = 0
        while !seq.isFinished, steps < 200 {
            _ = seq.advance()
            steps += 1
        }
        XCTAssertTrue(seq.isFinished)
        seq.cancelFinishAndResumeLoop()
        XCTAssertTrue(seq.looping)
        XCTAssertFalse(seq.isFinished)
        XCTAssertTrue(loopFrames.contains(try XCTUnwrap(seq.current)))
        for _ in 0..<(phone.loop.count * 2) {
            let frame = try XCTUnwrap(seq.advance())
            XCTAssertTrue(loopFrames.contains(frame))
            XCTAssertFalse(seq.isFinished)
        }
    }

    @MainActor
    func testSamePoseCompanionClearsTriggeredFinishAndKeepsLooping() throws {
        let pack = try PetPackLoader.bundled()
        let phone = try XCTUnwrap(pack.stateClips["play_phone"])
        let view = PixelSpriteLayerView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        view.install(pack)
        view.setReduceMotion(false)
        view.setPlaying(true)
        let desktop = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: 8)
        let companion = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: nil)
        view.play(.media, stateName: "play_phone", immediate: true, playback: desktop)
        view.finishLooping()
        var steps = 0
        while !view.isFinishingForTests, !view.isFinishedForTests, steps < 80 {
            view.advanceForTests()
            steps += 1
        }
        XCTAssertTrue(view.finishRequestedForTests || view.isFinishingForTests || view.isFinishedForTests)
        view.play(.media, stateName: "play_phone", immediate: true, playback: companion)
        XCTAssertFalse(view.finishRequestedForTests)
        XCTAssertFalse(view.isFinishedForTests)
        XCTAssertFalse(view.isFinishingForTests)
        XCTAssertTrue(view.isLoopingForTests)
        XCTAssertTrue(view.playbackRunningForTests)
        let loopFrames = Set(phone.loop)
        for _ in 0..<(phone.loop.count * 2) {
            view.advanceForTests()
            XCTAssertFalse(view.isFinishedForTests)
            XCTAssertTrue(view.isLoopingForTests)
        }
        XCTAssertTrue(loopFrames.contains(try XCTUnwrap(view.currentFrameForTests)))
    }

    @MainActor
    func testSamePoseCompanionResumesLoopAfterClipFinished() throws {
        let pack = try PetPackLoader.bundled()
        let phone = try XCTUnwrap(pack.stateClips["play_phone"])
        let view = PixelSpriteLayerView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        view.install(pack)
        view.setReduceMotion(false)
        view.setPlaying(true)
        let desktop = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: 8)
        let companion = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: nil)
        view.play(.media, stateName: "play_phone", immediate: true, playback: desktop)
        view.finishLooping()
        var steps = 0
        while !view.isFinishedForTests, steps < 200 {
            view.advanceForTests()
            steps += 1
        }
        XCTAssertTrue(view.isFinishedForTests)
        view.setPlaying(false)
        XCTAssertFalse(view.playbackRunningForTests)
        view.play(.media, stateName: "play_phone", immediate: true, playback: companion)
        view.setPlaying(true)
        XCTAssertFalse(view.isFinishedForTests)
        XCTAssertTrue(view.isLoopingForTests)
        XCTAssertTrue(view.playbackRunningForTests)
        let loopFrames = Set(phone.loop)
        XCTAssertTrue(loopFrames.contains(try XCTUnwrap(view.currentFrameForTests)))
        for _ in 0..<(phone.loop.count * 2) {
            view.advanceForTests()
            XCTAssertFalse(view.isFinishedForTests)
            XCTAssertTrue(view.isLoopingForTests)
        }
    }

    @MainActor
    func testSamePosePlayRestartsStoppedClock() throws {
        let pack = try PetPackLoader.bundled()
        let waiting = try XCTUnwrap(pack.stateClips["waiting"])
        let view = PixelSpriteLayerView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        view.install(pack)
        view.setReduceMotion(false)
        view.setPlaying(true)
        view.play(.media, reaction: .waiting, stateName: "waiting", immediate: true)
        XCTAssertTrue(view.playbackRunningForTests)
        view.setPlaying(false)
        XCTAssertFalse(view.playbackRunningForTests)
        view.play(.media, reaction: .waiting, stateName: "waiting", immediate: true)
        view.setPlaying(true)
        XCTAssertTrue(view.playbackRunningForTests)
        XCTAssertEqual(view.playingStateNameForTests, "waiting")
        XCTAssertTrue(Set(waiting.loop).contains(try XCTUnwrap(view.currentFrameForTests)))
    }

    @MainActor
    func testImmediateChatWaitingLeavesGuitarFrames() throws {
        let pack = try PetPackLoader.bundled()
        let guitar = try XCTUnwrap(pack.stateClips["play_guitar"])
        let waiting = try XCTUnwrap(pack.stateClips["waiting"])
        let view = PixelSpriteLayerView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        view.install(pack)
        view.setReduceMotion(false)
        view.setPlaying(true)
        let companion = PetClipPlaybackOptions(loopMode: .untilTold, timedLoopSeconds: nil)
        view.play(.media, stateName: "play_guitar", immediate: true, playback: companion)
        XCTAssertEqual(view.playingStateNameForTests, "play_guitar")
        view.play(.media, reaction: .waiting, stateName: "waiting", immediate: true)
        XCTAssertEqual(view.playingStateNameForTests, "waiting")
        XCTAssertTrue(view.playbackRunningForTests)
        let frame = try XCTUnwrap(view.currentFrameForTests)
        XCTAssertTrue(Set(waiting.start + waiting.loop).contains(frame))
        XCTAssertFalse(Set(guitar.end).contains(frame))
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