import XCTest
@testable import PixelPet

final class CompanionRhythmTests: XCTestCase {
    override func tearDown() {
        PetClipPolicy.sustainCompanionLoop = false
        super.tearDown()
    }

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

    func testSustainCompanionLoopDisablesTimedSceneClips() {
        PetClipPolicy.sustainCompanionLoop = true
        defer { PetClipPolicy.sustainCompanionLoop = false }
        for pose in CompanionActivityCadence.scenePoseNames {
            XCTAssertNil(PetClipPolicy.timedLoopSeconds(for: pose))
            XCTAssertEqual(PetClipPolicy.mode(for: pose), .forever)
        }
        XCTAssertEqual(PetClipPolicy.timedLoopSeconds(for: "eat"), 8)
    }

    func testDesktopCheerJumpUnaffectedWhenCompanionSustainOff() {
        PetClipPolicy.sustainCompanionLoop = false
        XCTAssertTrue(PetPoseDirector.shouldCheerJump(after: "play_game", roll: 0))
        XCTAssertFalse(PetPoseDirector.shouldCheerJump(after: "play_game", roll: 0.9))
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