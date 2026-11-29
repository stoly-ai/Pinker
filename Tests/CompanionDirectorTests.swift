import AppKit
import XCTest
@testable import PixelPet

final class CompanionDirectorTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    func testContinuousActivityRemindsAtFortyFiveMinutesAndThreeIdleMinutesReset() {
        var director = CompanionDirector()
        let start = date(hour: 10)
        XCTAssertNil(director.tick(sample(start, idle: 0)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(20 * 60), idle: 0)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(20 * 60), idle: 180)))
        let resumed = start.addingTimeInterval(20 * 60 + 1)
        XCTAssertNil(director.tick(sample(resumed, idle: 0)))
        XCTAssertNil(director.tick(sample(resumed.addingTimeInterval(44 * 60), idle: 0)))
        XCTAssertEqual(director.tick(sample(resumed.addingTimeInterval(45 * 60), idle: 0)), .overwork)
        XCTAssertNil(director.tick(sample(resumed.addingTimeInterval(45 * 60 + 5), idle: 0)))
        XCTAssertEqual(DialogueScene.overwork.pose, "failed")
    }

    func testIdleReminderFiresOnceUntilTheUserReturnsAndSkipsVideo() {
        var director = CompanionDirector()
        let start = date(hour: 15)
        XCTAssertEqual(director.tick(sample(start, idle: 6 * 60, pace: .moderate)), .idle)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(30), idle: 7 * 60, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(60), idle: 20, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(11 * 60), idle: 6 * 60, pace: .moderate)), .idle)
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(22 * 60), idle: 6 * 60, activity: .video, pace: .moderate)), .appVideo)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(23 * 60), idle: 8 * 60, activity: .video, pace: .moderate)))
        XCTAssertEqual(DialogueScene.idle.pose, "play_phone")
        XCTAssertEqual(DialogueScene.meal.pose, "eat")
    }

    func testMeetingFullscreenStealthAndCooldownStayQuiet() {
        var director = CompanionDirector()
        let start = date(hour: 11)
        XCTAssertNil(director.tick(sample(start, idle: 6 * 60, meeting: true)))
        XCTAssertNil(director.tick(sample(start, idle: 6 * 60, fullscreen: true)))
        XCTAssertNil(director.tick(sample(start, idle: 6 * 60, hidden: true)))
        XCTAssertNil(director.tick(sample(start, idle: 0, pace: .off)))
        XCTAssertEqual(director.tick(sample(start, idle: 30, activity: .working, pace: .moderate)), .appWorking)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(5 * 60), idle: 30, activity: .music, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(10 * 60), idle: 30, activity: .music, pace: .moderate)), .appMusic)
    }

    func testRecentTypingDefersAChattyLineButNotTheRestReminder() {
        var director = CompanionDirector()
        let start = date(hour: 16)
        XCTAssertNil(director.tick(sample(start, idle: 1, activity: .working, pace: .moderate)))
        XCTAssertEqual(
            director.tick(sample(start.addingTimeInterval(4), idle: 1, activity: .working, pace: .moderate)),
            .appWorking
        )
        var resting = CompanionDirector()
        XCTAssertNil(resting.tick(sample(start, idle: 0, pace: .moderate)))
        XCTAssertEqual(resting.tick(sample(start.addingTimeInterval(45 * 60), idle: 1, pace: .moderate)), .overwork)
    }

    func testGreetingsHappenOncePerSlotAndLinkToEat() {
        var director = CompanionDirector()
        let morning = date(hour: 8, minute: 30)
        XCTAssertEqual(director.tick(sample(morning, idle: 200, pace: .moderate)), .morning)
        XCTAssertNil(director.tick(sample(morning.addingTimeInterval(40 * 60), idle: 200, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(date(hour: 8, minute: 30, day: 2), idle: 200, pace: .moderate)), .morning)
        XCTAssertEqual(director.tick(sample(date(hour: 12, minute: 10, day: 2), idle: 200, pace: .moderate)), .meal)
        XCTAssertEqual(director.tick(sample(date(hour: 18, minute: 20, day: 2), idle: 200, pace: .moderate)), .meal)
        XCTAssertEqual(DialogueScene.meal.pose, "eat")
        let late = date(hour: 23, minute: 40, day: 2)
        XCTAssertEqual(director.tick(sample(late, idle: 200, pace: .moderate)), .lateNight)
        XCTAssertNil(director.tick(sample(date(hour: 1, minute: 10, day: 3), idle: 200, pace: .moderate)))
    }

    func testDialogueRotationDoesNotRepeatUntilThePoolWrapsAndFallsBack() {
        var rotator = DialogueRotator()
        let book = DialogueBook(lines: [.click: ["甲", "乙", "丙"]])
        var seen: [String] = []
        for _ in 0..<3 {
            seen.append(rotator.next(.click, from: book) { _ in 0 })
        }
        XCTAssertEqual(Set(seen), Set(["甲", "乙", "丙"]))
        XCTAssertEqual(rotator.next(.click, from: book) { _ in 0 }, seen[0])
        let fallback = rotator.next(.idle, from: DialogueBook(lines: [:])) { _ in 0 }
        XCTAssertFalse(fallback.isEmpty)
        XCTAssertNotEqual(fallback, "……")
    }

    @MainActor
    func testClickingTheBubbleKeepsTheLineForTextChat() {
        let panel = CompanionBubblePanel()
        var opened: String?
        panel.onActivate = { opened = $0 }
        panel.present("太晚啦。", above: CGRect(x: 20, y: 20, width: 100, height: 100),
                      in: CGRect(x: 0, y: 0, width: 800, height: 600), seconds: 6)
        XCTAssertFalse(panel.canBecomeKey)
        panel.performClick()
        XCTAssertEqual(opened, "太晚啦。")
        XCTAssertEqual(ChatExperience.prompt(opening: opened ?? "", typed: "我还在写"),
                       "（桌宠刚说：太晚啦。）\n用户接着说：我还在写")
        XCTAssertFalse(panel.isVisible)
    }

    private func sample(_ now: Date, idle: TimeInterval, activity: CompanionActivity = .none,
                        fullscreen: Bool = false, hidden: Bool = false, paused: Bool = false,
                        meeting: Bool = false, pace: CompanionPace = .quiet) -> CompanionSample {
        CompanionSample(now: now, idleSeconds: idle, activity: activity, fullscreen: fullscreen,
                        hidden: hidden, paused: paused, meeting: meeting, pace: pace)
    }

    private func date(hour: Int, minute: Int = 0, day: Int = 1) -> Date {
        var parts = DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)
        parts.timeZone = calendar.timeZone
        return calendar.date(from: parts)!
    }
}
