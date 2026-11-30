import AppKit
import CoreAudio
import XCTest
@testable import PixelPet

final class CompanionDirectorTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    func testContinuousActivityRemindsAtFortyFiveMinutesAndThreeIdleMinutesReset() {
        var director = isolatedDirector()
        let start = date(hour: 10)
        XCTAssertNil(work(&director, from: start, duration: 20 * 60))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(20 * 60 + 5), idle: 180)))
        let resumed = start.addingTimeInterval(20 * 60 + 10)
        XCTAssertEqual(work(&director, from: resumed, duration: 45 * 60), .overwork)
        XCTAssertNil(director.tick(sample(resumed.addingTimeInterval(45 * 60 + 5), idle: 0)))
        XCTAssertEqual(DialogueScene.overwork.pose, "failed")
    }

    func testIdleReminderFiresOnceUntilTheUserReturnsAndSkipsVideo() {
        var director = isolatedDirector()
        let start = date(hour: 15)
        XCTAssertEqual(director.tick(sample(start, idle: 6 * 60, pace: .moderate)), .idle)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(30), idle: 7 * 60, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(60), idle: 20, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(11 * 60), idle: 6 * 60, pace: .moderate)), .idle)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(22 * 60), idle: 6 * 60, activity: .video, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(22 * 60 + 20), idle: 6 * 60, activity: .video, pace: .moderate)), .appVideo)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(23 * 60), idle: 8 * 60, activity: .video, pace: .moderate)))
        XCTAssertEqual(DialogueScene.idle.pose, "play_phone")
        XCTAssertEqual(DialogueScene.meal.pose, "eat")
        XCTAssertEqual(DialogueScene.appMusic.pose, "strumming_guitar")
        XCTAssertEqual(DialogueScene.appBrowsing.pose, "play_phone")
        XCTAssertEqual(DialogueScene.petting.pose, "jumping")
        XCTAssertEqual(DialogueScene.lateNight.pose, "waiting")
    }

    func testMeetingFullscreenStealthAndCooldownStayQuiet() {
        var director = isolatedDirector()
        let start = date(hour: 11)
        XCTAssertNil(director.tick(sample(start, idle: 6 * 60, meeting: true)))
        XCTAssertNil(director.tick(sample(start, idle: 6 * 60, fullscreen: true)))
        XCTAssertNil(director.tick(sample(start, idle: 6 * 60, hidden: true)))
        XCTAssertNil(director.tick(sample(start, idle: 0, pace: .off)))
        XCTAssertNil(director.tick(sample(start, idle: 30, activity: .working, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(20), idle: 30, activity: .working, pace: .moderate)), .appWorking)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(5 * 60), idle: 30, activity: .music, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(10 * 60), idle: 30, activity: .music, pace: .moderate)))
        XCTAssertEqual(
            director.tick(sample(start.addingTimeInterval(10 * 60 + 40), idle: 30, activity: .music, pace: .moderate)),
            .appMusic
        )
    }

    func testRecentTypingDefersAChattyLineAndKeepsDeferringWhileTyping() {
        var director = isolatedDirector()
        let start = date(hour: 16)
        XCTAssertNil(director.tick(sample(start, idle: 1, activity: .working, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(20), idle: 1, activity: .working, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(24), idle: 1, activity: .working, pace: .moderate)))
        XCTAssertEqual(
            director.tick(sample(start.addingTimeInterval(28), idle: 4, activity: .working, pace: .moderate)),
            .appWorking
        )
        var resting = isolatedDirector()
        XCTAssertNil(resting.tick(sample(start, idle: 0, pace: .moderate)))
        XCTAssertNil(work(&resting, from: start, duration: 44 * 60, pace: .moderate))
        XCTAssertEqual(resting.tick(sample(start.addingTimeInterval(45 * 60), idle: 1, pace: .moderate)), .overwork)
    }

    func testOverworkPendingIsClearedAfterAThreeMinuteBreakEvenIfTheNextSampleIsActive() {
        var director = isolatedDirector()
        let start = date(hour: 14)
        XCTAssertNil(director.tick(sample(start, idle: 0)))
        XCTAssertNil(work(&director, from: start, duration: 44 * 60))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(45 * 60), idle: 0, hidden: true)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(45 * 60 + 181), idle: 181)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(45 * 60 + 185), idle: 0)))
        let resumed = start.addingTimeInterval(45 * 60 + 185)
        XCTAssertEqual(work(&director, from: resumed, duration: 45 * 60), .overwork)
    }

    func testRestBetweenSamplesResetsOverworkEvenWhenIdleIsAlreadyShort() {
        var director = isolatedDirector()
        let start = date(hour: 14)
        XCTAssertNil(director.tick(sample(start, idle: 0)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(5), idle: 0)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(5 + 240), idle: 8)))
        XCTAssertNil(work(&director, from: start.addingTimeInterval(5 + 245), duration: 44 * 60))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(5 + 245 + 44 * 60), idle: 0)))
    }

    func testAppCareWaitsForAStableDwell() {
        var director = isolatedDirector()
        let start = date(hour: 11)
        XCTAssertNil(director.tick(sample(start, idle: 30, activity: .working, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(10), idle: 30, activity: .working, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(20), idle: 30, activity: .working, pace: .moderate)), .appWorking)
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(21), idle: 30, activity: .video, pace: .moderate)))
    }

    func testAppCareResetsDwellWhenTheCategoryChanges() {
        var director = isolatedDirector()
        let start = date(hour: 11)
        XCTAssertNil(director.tick(sample(start, idle: 30, activity: .working, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(15), idle: 30, activity: .music, pace: .moderate)))
        XCTAssertNil(director.tick(sample(start.addingTimeInterval(20), idle: 30, activity: .video, pace: .moderate)))
        XCTAssertEqual(director.tick(sample(start.addingTimeInterval(40), idle: 30, activity: .video, pace: .moderate)), .appVideo)
    }

    func testGreetingOncePerSlotSurvivesARestartViaDefaults() {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var first = CompanionDirector(defaults: defaults)
        let morning = date(hour: 8, minute: 30)
        XCTAssertEqual(first.tick(sample(morning, idle: 200, pace: .moderate)), .morning)
        var second = CompanionDirector(defaults: defaults)
        XCTAssertNil(second.tick(sample(morning.addingTimeInterval(60), idle: 200, pace: .moderate)))
        XCTAssertEqual(second.tick(sample(date(hour: 8, minute: 30, day: 2), idle: 200, pace: .moderate)), .morning)
    }

    func testGreetingsHappenOncePerSlotAndLinkToEat() {
        var director = isolatedDirector()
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

    func testDialogueRotationDoesNotRepeatUntilThePoolWrapsAndFallsBack() throws {
        var rotator = DialogueRotator()
        let book = DialogueBook(lines: [.click: ["甲", "乙", "丙"]])
        var seen: [String] = []
        for _ in 0..<3 {
            seen.append(rotator.next(.click, from: book) { _ in 0 })
        }
        XCTAssertEqual(Set(seen), Set(["甲", "乙", "丙"]))
        XCTAssertEqual(rotator.next(.click, from: book) { _ in 0 }, seen[0])
        rotator.reset()
        XCTAssertEqual(rotator.next(.click, from: book) { _ in 0 }, seen[0])
        let fallback = rotator.next(.idle, from: DialogueBook(lines: [:])) { _ in 0 }
        XCTAssertFalse(fallback.isEmpty)
        XCTAssertNotEqual(fallback, "……")
        XCTAssertEqual(DialogueBook.fallback.lines[.click]?.first, "怎么了呢？")
        XCTAssertTrue(DialogueCatalog.bundled().lines[.click]?.contains("你无聊了吗？要找我玩吗？") == true)
        XCTAssertNotEqual(DialogueCatalog.bundled().lines[.click], DialogueBook.fallback.lines[.click])
        try inTemporaryDirectory { directory in
            XCTAssertEqual(DialogueCatalog.book(forImported: directory), .fallback)
            XCTAssertNotEqual(DialogueCatalog.book(forImported: PetPackLoader.bundledDirectory()), .fallback)
        }
    }

    func testSamePathDialogueReplacementResetsRotationKey() throws {
        try inTemporaryDirectory { directory in
            try writeDialogues(["click": ["甲", "乙"]], at: directory)
            let first = DialogueCatalog.book(forImported: directory)
            XCTAssertTrue(DialogueCatalog.shouldResetRotation(previousDirectory: nil, previousBook: .fallback,
                                                              directory: directory, book: first))
            var rotator = DialogueRotator()
            XCTAssertTrue(["甲", "乙"].contains(rotator.next(.click, from: first) { $0 - 1 }))

            try writeDialogues(["click": ["丙"]], at: directory)
            let replaced = DialogueCatalog.book(forImported: directory)
            XCTAssertTrue(DialogueCatalog.shouldResetRotation(previousDirectory: directory, previousBook: first,
                                                              directory: directory, book: replaced))
            rotator.reset()
            XCTAssertEqual(rotator.next(.click, from: replaced) { $0 - 1 }, "丙")

            try FileManager.default.removeItem(at: directory.appendingPathComponent("dialogues.json"))
            let deleted = DialogueCatalog.book(forImported: directory)
            XCTAssertEqual(deleted, .fallback)
            XCTAssertTrue(DialogueCatalog.shouldResetRotation(previousDirectory: directory, previousBook: replaced,
                                                              directory: directory, book: deleted))
        }
    }

    func testDialogueBookEqualityDoesNotCollideOnUnitSeparator() {
        let split = DialogueBook(lines: [.click: ["甲", "乙"]])
        let joined = DialogueBook(lines: [.click: ["甲\u{1F}乙"]])
        XCTAssertNotEqual(split, joined)
        let directory = URL(fileURLWithPath: "/tmp/pixelpet-pack")
        XCTAssertTrue(DialogueCatalog.shouldResetRotation(previousDirectory: directory, previousBook: split,
                                                          directory: directory, book: joined))
        XCTAssertFalse(DialogueCatalog.shouldResetRotation(previousDirectory: directory, previousBook: split,
                                                           directory: directory, book: split))
    }

    private func inTemporaryDirectory(_ work: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        try work(url)
    }

    @MainActor
    func testClickingTheBubbleKeepsTheLineForTextChat() {
        let panel = CompanionBubblePanel()
        var opened: String?
        panel.onActivate = { opened = $0 }
        panel.present("太晚啦。", above: CGRect(x: 20, y: 20, width: 100, height: 100),
                      in: CGRect(x: 0, y: 0, width: 800, height: 600), seconds: 6)
        XCTAssertTrue(panel.usesSystemGlassForTests)
        XCTAssertFalse(panel.canBecomeKey)
        panel.performClick()
        XCTAssertEqual(opened, "太晚啦。")
        XCTAssertEqual(ChatExperience.prompt(opening: opened ?? "", typed: "我还在写"),
                       "（桌宠刚说：太晚啦。）\n用户接着说：我还在写")
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.remainingFade)
    }

    @MainActor
    func testHoverStoresRemainingFadeAndRestoresItOnExit() throws {
        let panel = CompanionBubblePanel()
        panel.present("在呢。", above: CGRect(x: 20, y: 20, width: 100, height: 100),
                      in: CGRect(x: 0, y: 0, width: 800, height: 600), seconds: 6)
        panel.setHoveringForTests(true)
        let held = try XCTUnwrap(panel.remainingFade)
        XCTAssertGreaterThan(held, 5)
        panel.setHoveringForTests(false)
        let resumed = try XCTUnwrap(panel.remainingFade)
        XCTAssertEqual(resumed, held, accuracy: 0.3)
        panel.orderOut(nil)
        XCTAssertNil(panel.remainingFade)
    }

    @MainActor
    func testHoverDuringFadeKeepsTheBubbleAndResumesOnExit() {
        let panel = CompanionBubblePanel()
        panel.present("在呢。", above: CGRect(x: 20, y: 20, width: 100, height: 100),
                      in: CGRect(x: 0, y: 0, width: 800, height: 600), seconds: 6)
        panel.beginFadeForTests()
        XCTAssertTrue(panel.isFadingForTests)
        panel.setHoveringForTests(true)
        spin(0.45)
        XCTAssertEqual(panel.displayedLine, "在呢。")
        XCTAssertTrue(panel.isVisible)
        panel.setHoveringForTests(false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.displayedLine, "在呢。")
        XCTAssertGreaterThan(panel.remainingFade ?? 0, 0.1)
        panel.orderOut(nil)
    }

    @MainActor
    func testPresentingANewLineDuringFadeDoesNotHideTheNewBubble() {
        let panel = CompanionBubblePanel()
        panel.present("旧句。", above: CGRect(x: 20, y: 20, width: 100, height: 100),
                      in: CGRect(x: 0, y: 0, width: 800, height: 600), seconds: 6)
        panel.beginFadeForTests()
        XCTAssertTrue(panel.isFadingForTests)
        panel.present("新句。", above: CGRect(x: 20, y: 20, width: 100, height: 100),
                      in: CGRect(x: 0, y: 0, width: 800, height: 600), seconds: 6)
        spin(0.45)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.displayedLine, "新句。")
        XCTAssertGreaterThan(panel.remainingFade ?? 0, 4)
        panel.orderOut(nil)
    }

    @MainActor
    func testBubbleSitsAboveThePaintedHair() {
        let panel = CompanionBubblePanel()
        let pet = CGRect(x: 100, y: 80, width: 256, height: 353)
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let head = PetWindowGeometry.spriteHeadHeight(frameWidth: 256, frameHeight: 256, anchorY: 0.88)
        panel.present("怎么了呢？", above: pet, in: bounds, seconds: 6, headHeight: head)
        XCTAssertEqual(panel.frame.minY, pet.minY + head + PetWindowGeometry.bubbleGap, accuracy: 0.5)
        panel.orderOut(nil)
    }

    func testFullscreenUsesTheScreenThatContainsTheWindow() {
        let secondary = CGRect(x: 1920, y: 0, width: 1280, height: 800)
        XCTAssertTrue(CompanionFullscreen.covers(window: CGRect(x: 1920, y: 0, width: 1280, height: 800), screen: secondary))
        XCTAssertFalse(CompanionFullscreen.covers(window: CGRect(x: 1920, y: 0, width: 400, height: 300), screen: secondary))
        XCTAssertFalse(CompanionFullscreen.covers(window: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                                  screen: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
    }

    func testFullscreenPicksStackedDisplaysByOverlapAndRejectsPartialCoverage() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let screens = [main, above]
        XCTAssertTrue(CompanionFullscreen.covers(window: above, screens: screens))
        XCTAssertTrue(CompanionFullscreen.covers(window: main, screens: screens))
        XCTAssertFalse(CompanionFullscreen.covers(window: CGRect(x: 960, y: 0, width: 1920, height: 1080),
                                                  screens: screens))
        XCTAssertFalse(CompanionFullscreen.covers(window: CGRect(x: 200, y: 200, width: 1920, height: 1080),
                                                  screen: main))
        XCTAssertFalse(CompanionFullscreen.covers(window: CGRect(x: 0, y: -540, width: 1920, height: 1080),
                                                  screens: screens))
    }

    func testMeetingOccupancyORsInjectedCameraAndMicrophoneChecks() {
        let occupied = MeetingOccupancy(cameraInUse: { false }, microphoneInUse: { true })
        XCTAssertTrue(occupied.isMeeting())
        let quiet = MeetingOccupancy(cameraInUse: { false }, microphoneInUse: { false })
        XCTAssertFalse(quiet.isMeeting())
        XCTAssertEqual(Optional(MeetingHardware.bufferListHeaderBytes),
                       MemoryLayout<AudioBufferList>.offset(of: \.mBuffers))
        XCTAssertEqual(MemoryLayout<AudioBuffer>.stride, 16)
        XCTAssertFalse(MeetingHardware.bufferListIsValid(byteCount: 23, bufferCount: 1))
        XCTAssertTrue(MeetingHardware.bufferListIsValid(byteCount: 24, bufferCount: 1))
        XCTAssertFalse(MeetingHardware.bufferListIsValid(byteCount: 2, bufferCount: 1))
    }

    private func sample(_ now: Date, idle: TimeInterval, activity: CompanionActivity = .none,
                        fullscreen: Bool = false, hidden: Bool = false, paused: Bool = false,
                        meeting: Bool = false, pace: CompanionPace = .quiet) -> CompanionSample {
        CompanionSample(now: now, idleSeconds: idle, activity: activity, fullscreen: fullscreen,
                        hidden: hidden, paused: paused, meeting: meeting, pace: pace)
    }

    private func isolatedDirector() -> CompanionDirector {
        let domain = "PixelPet.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        return CompanionDirector(defaults: defaults)
    }

    @discardableResult
    private func work(_ director: inout CompanionDirector, from start: Date, duration: TimeInterval,
                      idle: TimeInterval = 0, pace: CompanionPace = .quiet,
                      step: TimeInterval = 30) -> DialogueScene? {
        var t = start
        let end = start.addingTimeInterval(duration)
        while true {
            if let scene = director.tick(sample(t, idle: idle, pace: pace)) { return scene }
            if t >= end { return nil }
            t = min(t.addingTimeInterval(step), end)
        }
    }

    private func date(hour: Int, minute: Int = 0, day: Int = 1) -> Date {
        var parts = DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)
        parts.timeZone = calendar.timeZone
        return calendar.date(from: parts)!
    }

    private func writeDialogues(_ lines: [String: [String]], at directory: URL) throws {
        try JSONSerialization.data(withJSONObject: lines)
            .write(to: directory.appendingPathComponent("dialogues.json"))
    }

    @MainActor
    private func spin(_ seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    func testReviewQuotaCapsAtThreePerDayAcrossRestarts() throws {
        let suite = "PixelPet.Tests.ReviewQuota.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date()
        let director1 = CompanionDirector(defaults: defaults)
        XCTAssertTrue(director1.canShowReviewBubble(on: now))
        director1.recordReviewBubbleShown(on: now)
        director1.recordReviewBubbleShown(on: now)

        let director2 = CompanionDirector(defaults: defaults)
        XCTAssertEqual(director2.reviewCountToday(on: now), 2)
        XCTAssertTrue(director2.canShowReviewBubble(on: now))
        director2.recordReviewBubbleShown(on: now)
        XCTAssertFalse(director2.canShowReviewBubble(on: now))

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        XCTAssertTrue(director2.canShowReviewBubble(on: tomorrow))
    }

    @MainActor
    func testBubbleHUDCaptureNoticeShowsAndTriggersUndo() {
        var undone = false
        let hud = BubbleHUDPanel { _ in }
        hud.showCaptureNotice("已顺手记下：周五前交周报", autoDismissAfter: 0) {
            undone = true
        }
        XCTAssertTrue(hud.chromeLabelsForTests.contains("已顺手记下：周五前交周报"))
        hud.performCaptureUndoForTests()
        XCTAssertTrue(undone)
        XCTAssertFalse(hud.chromeLabelsForTests.contains("已顺手记下：周五前交周报"))
    }

    @MainActor
    func testPreviewMeetingFullscreenAndLockDoNotConsumeTodoOrReviewQuota() throws {
        let suite = "PixelPet.Tests.SchedulerGuard.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let desktop = PetDesktopController(defaults: defaults)
        desktop.start()
        var isMeeting = false
        var isFullscreen = false
        let scheduler = CompanionScheduler(
            desktop: desktop,
            defaults: defaults,
            idleSeconds: { 10 },
            meeting: { isMeeting },
            fullscreen: { isFullscreen },
            pace: { .quiet }
        )

        var remindedTodos: [String] = []
        var promptedReviews: [String] = []
        scheduler.nextDueTodo = { _ in nil }
        scheduler.onTodoReminded = { id, _ in remindedTodos.append(id) }
        scheduler.nextDueReviewCard = { _ in (id: "r1", topic: "Actor") }
        scheduler.onReviewPrompted = { id, _ in promptedReviews.append(id) }

        // 1. 试动作预览期间不扣复习额度
        desktop.previewPose("idle")
        scheduler.evaluateTick(now: Date())
        XCTAssertTrue(promptedReviews.isEmpty)
        XCTAssertEqual(CompanionDirector(defaults: defaults).reviewCountToday(on: Date()), 0)

        // 2. 开会 / 全屏 / 锁屏期间不扣额度也不标待办已提醒
        let desktop2 = PetDesktopController(defaults: defaults)
        desktop2.start()
        let scheduler2 = CompanionScheduler(
            desktop: desktop2,
            defaults: defaults,
            idleSeconds: { 10 },
            meeting: { isMeeting },
            fullscreen: { isFullscreen },
            pace: { .quiet }
        )
        scheduler2.nextDueTodo = { _ in (id: "t1", title: "交周报") }
        scheduler2.onTodoReminded = { id, _ in remindedTodos.append(id) }
        isMeeting = true
        scheduler2.evaluateTick(now: Date())
        XCTAssertTrue(remindedTodos.isEmpty)

        isMeeting = false
        isFullscreen = true
        scheduler2.evaluateTick(now: Date())
        XCTAssertTrue(remindedTodos.isEmpty)

        isFullscreen = false
        desktop2.send(.systemPauseChanged(reason: .screenLock, isPaused: true))
        scheduler2.evaluateTick(now: Date())
        XCTAssertTrue(remindedTodos.isEmpty)

        // 3. 恢复后正常触发
        desktop2.send(.systemPauseChanged(reason: .screenLock, isPaused: false))
        scheduler2.evaluateTick(now: Date())
        XCTAssertEqual(remindedTodos, ["t1"])
    }

    @MainActor
    func testIdleSleepTriggersAfterRestartWithoutOpeningManagementWindow() async throws {
        let suite = "PixelPet.Tests.RestartIdleSleep.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ModelPreferenceKey.sleepPrivacy)
        defaults.set(true, forKey: ModelPreferenceKey.sleepEnabled)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let container = try AppContainer(
            memoryDirectory: dir.appendingPathComponent("memory"),
            runtimeDirectory: dir.appendingPathComponent("runtime"),
            keys: KeychainAPIKeyStore(gateway: KeychainGateway(
                read: { _ in nil },
                update: { _, _ in .updated },
                add: { _, _ in },
                remove: { _ in }
            )),
            defaults: defaults
        )
        let desktop = PetDesktopController(defaults: defaults)
        let experience = ChatExperience(desktop: desktop)
        experience.setContainer(container)
        experience.start()

        let triggered = expectation(description: "idle sleep triggered")
        experience.autoConsolidateForTests = { () -> SleepConsolidationResult in
            triggered.fulfill()
            return .nothingToConsolidate
        }
        await experience.runIdleSleepTick()
        await fulfillment(of: [triggered], timeout: 2)
        experience.stopIdleSleepScheduler()
    }

    @MainActor
    func testInFlightIdleSleepIsCancelledOnSystemPauseOrStealth() async throws {
        let suite = "PixelPet.Tests.CancelIdleSleep.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ModelPreferenceKey.sleepPrivacy)
        defaults.set(true, forKey: ModelPreferenceKey.sleepEnabled)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let container = try AppContainer(
            memoryDirectory: dir.appendingPathComponent("memory"),
            runtimeDirectory: dir.appendingPathComponent("runtime"),
            keys: KeychainAPIKeyStore(gateway: KeychainGateway(
                read: { _ in nil },
                update: { _, _ in .updated },
                add: { _, _ in },
                remove: { _ in }
            )),
            defaults: defaults
        )
        let desktop = PetDesktopController(defaults: defaults)
        let experience = ChatExperience(desktop: desktop)
        experience.setContainer(container)
        experience.start()

        let started = expectation(description: "idle sleep started")
        let cancelled = expectation(description: "idle sleep cancelled")
        experience.autoConsolidateForTests = { () -> SleepConsolidationResult in
            started.fulfill()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            cancelled.fulfill()
            return .disabled
        }

        let tickTask = Task { @MainActor in
            await experience.runIdleSleepTick()
        }
        await fulfillment(of: [started], timeout: 2)
        experience.setSystemPaused(true)
        await tickTask.value
        await fulfillment(of: [cancelled], timeout: 2)
        experience.stopIdleSleepScheduler()
    }

    @MainActor
    func testRealStoreThreeTabPersistenceAndCorruptLaneError() async throws {
        let suite = "PixelPet.Tests.RealThreeTab.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let memDir = dir.appendingPathComponent("memory")
        let runDir = dir.appendingPathComponent("runtime")
        defer { try? FileManager.default.removeItem(at: dir) }

        let gateway = KeychainGateway(
            read: { _ in nil }, update: { _, _ in .updated }, add: { _, _ in }, remove: { _ in }
        )
        let container1 = try AppContainer(
            memoryDirectory: memDir, runtimeDirectory: runDir,
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )
        let book1 = container1.makeMemoryBook()
        book1.newAboutMeText = "喜欢喝热茶"
        await book1.addAboutMe()
        book1.newTodoTitle = "交周报"
        await book1.addTodo()

        // 模拟重启后持久化保留
        let container2 = try AppContainer(
            memoryDirectory: memDir, runtimeDirectory: runDir,
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )
        let book2 = container2.makeMemoryBook()
        await book2.loadAll()
        XCTAssertEqual(book2.aboutMeEntries.map(\.text), ["喜欢喝热茶"])
        XCTAssertEqual(book2.todos.map(\.title), ["交周报"])

        // 编辑「关于我」并验证真正落盘更新
        let firstAbout = try XCTUnwrap(book2.aboutMeEntries.first)
        book2.beginEditAboutMe(firstAbout)
        book2.editingAboutMeText = "喜欢红茶"
        await book2.saveEditAboutMe()
        XCTAssertEqual(book2.status, "已更新")

        let container2b = try AppContainer(
            memoryDirectory: memDir, runtimeDirectory: runDir,
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )
        let book2b = container2b.makeMemoryBook()
        await book2b.loadAll()
        XCTAssertEqual(book2b.aboutMeEntries.map(\.text), ["喜欢红茶"])
        _ = try await container2b.memory.addReviewCard(topic: "Actor", question: "作用？", answer: "隔离状态", at: Date())

        // 损坏根目录实际的 todos.json 后重启：状态提示错误，另两栏（「关于我」与「复习卡片」）均正常显示
        let todosFile = memDir.appendingPathComponent("todos.json")
        try Data("{broken json".utf8).write(to: todosFile)
        let container3 = try AppContainer(
            memoryDirectory: memDir, runtimeDirectory: runDir,
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )
        let book3 = container3.makeMemoryBook()
        await book3.loadAll()
        XCTAssertFalse(book3.status.isEmpty)
        XCTAssertEqual(book3.aboutMeEntries.map(\.text), ["喜欢红茶"])
        XCTAssertEqual(book3.reviewCards.map(\.topic), ["Actor"])
    }

    @MainActor
    func testStaleEditDraftAfterBackgroundRefreshDoesNotOverwrite() async throws {
        let suite = "PixelPet.Tests.StaleEditDraft.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let memDir = dir.appendingPathComponent("memory")
        defer { try? FileManager.default.removeItem(at: dir) }
        let gateway = KeychainGateway(
            read: { _ in nil }, update: { _, _ in .updated }, add: { _, _ in }, remove: { _ in }
        )
        let container = try AppContainer(
            memoryDirectory: memDir, runtimeDirectory: dir.appendingPathComponent("runtime"),
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )
        let book = container.makeMemoryBook()
        book.newAboutMeText = "喜欢绿茶"
        await book.addAboutMe()
        let opened = try XCTUnwrap(book.aboutMeEntries.first)

        // 打开编辑后，另一路写入并刷新列表，模拟编辑期间后台自动整理。
        book.beginEditAboutMe(opened)
        book.editingAboutMeText = "喜欢红茶"
        let listed = try await container.memory.listAboutMe()
        let oldHash = try XCTUnwrap(listed.first?.versionHash)
        var newer = try XCTUnwrap(listed.first)
        newer.text = "喜欢乌龙茶"
        newer.updatedAt = Date().addingTimeInterval(1)
        _ = try await container.memory.updateAboutMe(newer, expectedHash: oldHash)
        await book.loadAll()
        XCTAssertEqual(book.aboutMeEntries.map(\.text), ["喜欢乌龙茶"])

        // 提交旧草稿应触发版本冲突，草稿保留，磁盘上的较新内容不被覆盖。
        await book.saveEditAboutMe()
        XCTAssertTrue(book.status.contains("已有更新"), book.status)
        XCTAssertEqual(book.editingAboutMeID, opened.id)
        XCTAssertEqual(book.editingAboutMeText, "喜欢红茶")

        let reopened = try AppContainer(
            memoryDirectory: memDir, runtimeDirectory: dir.appendingPathComponent("runtime"),
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )
        let book2 = reopened.makeMemoryBook()
        await book2.loadAll()
        XCTAssertEqual(book2.aboutMeEntries.map(\.text), ["喜欢乌龙茶"])
    }

    @MainActor
    func testCaptureNoticeUndoDeletesFromRealStore() async throws {
        let suite = "PixelPet.Tests.CaptureUndo.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gateway = KeychainGateway(
            read: { _ in nil }, update: { _, _ in .updated }, add: { _, _ in }, remove: { _ in }
        )
        let container = try AppContainer(
            memoryDirectory: dir.appendingPathComponent("memory"),
            runtimeDirectory: dir.appendingPathComponent("runtime"),
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )

        let book = container.makeMemoryBook()
        book.newTodoTitle = "买猫粮"
        await book.addTodo()
        let savedID = try XCTUnwrap(book.todos.first?.id)
        let notice = MemoryCaptureNotice(id: savedID, kind: .todo, summary: "买猫粮")

        let undone = expectation(description: "hud undo deletes from store")
        let hud = BubbleHUDPanel { _ in }
        hud.showCaptureNotice("已顺手记下：\(notice.summary)", autoDismissAfter: 0) {
            Task { @MainActor in
                await container.deleteCapturedMemory(notice)
                undone.fulfill()
            }
        }
        hud.performCaptureUndoForTests()
        await fulfillment(of: [undone], timeout: 2)
        await book.loadAll()
        XCTAssertTrue(book.todos.isEmpty)

        // 不可撤销的通知传 nil 时不触发撤销
        hud.showCaptureNotice("已完成：买猫粮", autoDismissAfter: 0, onUndo: nil)
        XCTAssertTrue(hud.chromeLabelsForTests.contains("已完成：买猫粮"))
    }

    @MainActor
    func testSettingsSleepToggleCancelsInFlightConsolidation() async throws {
        let suite = "PixelPet.Tests.SettingsToggleCancel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ModelPreferenceKey.sleepEnabled)
        defaults.set(true, forKey: ModelPreferenceKey.sleepPrivacy)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gateway = KeychainGateway(
            read: { _ in nil }, update: { _, _ in .updated }, add: { _, _ in }, remove: { _ in }
        )
        let container = try AppContainer(
            memoryDirectory: dir.appendingPathComponent("memory"),
            runtimeDirectory: dir.appendingPathComponent("runtime"),
            keys: KeychainAPIKeyStore(gateway: gateway), defaults: defaults
        )

        let desktop = PetDesktopController(defaults: defaults)
        let experience = ChatExperience(desktop: desktop)
        experience.setContainer(container)
        experience.start()
        let wired = experience.connect(container)

        let started = expectation(description: "consolidation started")
        let cancelled = expectation(description: "consolidation cancelled")
        experience.autoConsolidateForTests = { () -> SleepConsolidationResult in
            started.fulfill()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            cancelled.fulfill()
            return .disabled
        }

        let tickTask = Task { @MainActor in
            await experience.runIdleSleepTick()
        }
        await fulfillment(of: [started], timeout: 2)
        wired.settings.setSleepEnabled(false)
        await tickTask.value
        await fulfillment(of: [cancelled], timeout: 2)
        experience.stopIdleSleepScheduler()
    }
}
