import AppKit
import ApplicationServices
import Foundation

/// Polls idle time and app category, then asks the pet to show one local line.
@MainActor
final class CompanionScheduler {
    private let desktop: PetDesktopController
    private var director: CompanionDirector
    private var rotator = DialogueRotator()
    private var book = DialogueBook.fallback
    private var bookDirectory: URL?
    private var bookStamp: Date?
    private var silenced = false
    private var task: Task<Void, Never>?
    private let idleSeconds: () -> TimeInterval
    private let meeting: () -> Bool
    private let fullscreen: () -> Bool
    private let pace: () -> CompanionPace
    var onOpenChat: ((String) -> Void)?
    var nextDueTodo: ((Date) -> (id: String, title: String)?)?
    var onTodoReminded: ((String, Date) -> Void)?
    var nextDueReviewCard: ((Date) -> (id: String, topic: String)?)?
    var onReviewPrompted: ((String, Date) -> Void)?

    init(desktop: PetDesktopController,
         defaults: UserDefaults = .standard,
         idleSeconds: @escaping () -> TimeInterval = {
             CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                     eventType: CGEventType(rawValue: UInt32.max)!)
         },
         meeting: @escaping () -> Bool = { MeetingOccupancy.live.isMeeting() },
         fullscreen: @escaping () -> Bool = { CompanionFullscreen.frontmostCoversScreen() },
         pace: @escaping () -> CompanionPace) {
        self.desktop = desktop
        self.director = CompanionDirector(defaults: defaults)
        self.idleSeconds = idleSeconds
        self.meeting = meeting
        self.fullscreen = fullscreen
        self.pace = pace
    }

    func start() {
        reloadBook()
        desktop.lineForReaction = { [weak self] reaction in self?.reactionLine(reaction) }
        desktop.onCompanionLine = { [weak self] line in self?.onOpenChat?(line) }
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    func reloadBook() {
        let directory = desktop.activePackDirectory
        let next = DialogueCatalog.book(forImported: directory)
        if DialogueCatalog.shouldResetRotation(previousDirectory: bookDirectory, previousBook: book,
                                               directory: directory, book: next) {
            rotator.reset()
            bookDirectory = directory
        }
        book = next
        bookStamp = DialogueCatalog.dialoguesStamp(directory: directory)
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func refreshBookIfNeeded() {
        let directory = desktop.activePackDirectory
        let stamp = DialogueCatalog.dialoguesStamp(directory: directory)
        if directory?.path != bookDirectory?.path || stamp != bookStamp {
            reloadBook()
        }
    }

    private func reactionLine(_ reaction: PetReaction) -> String? {
        refreshBookIfNeeded()
        switch reaction {
        case .wave, .surprised: return rotator.next(.click, from: book)
        case .happy: return rotator.next(.petting, from: book)
        case .landed, .returned: return nil
        }
    }

    private func tick() {
        evaluateTick(now: Date(), calendar: .current)
    }

    func evaluateTick(now: Date, calendar: Calendar = .current) {
        refreshBookIfNeeded()
        let flags = desktop.companionSampleFlags()
        let sample = CompanionSample(
            now: now, idleSeconds: idleSeconds(), activity: flags.activity,
            fullscreen: fullscreen(), hidden: flags.hidden, paused: flags.paused,
            meeting: meeting(), pace: pace()
        )
        desktop.noteAmbient(idleSeconds: sample.idleSeconds, activity: sample.activity)
        let nowSilent = sample.pace == .off || sample.meeting || sample.fullscreen || sample.hidden || sample.paused
        if nowSilent, !silenced { desktop.dismissCompanion() }
        silenced = nowSilent

        if !nowSilent, let todo = nextDueTodo?(now) {
            if desktop.showCompanion(line: "提醒一下：\(todo.title)（点我可以说「做完了」）", pose: "idle") {
                onTodoReminded?(todo.id, now)
            }
            return
        }
        if let scene = director.tick(sample, calendar: calendar) {
            let line = rotator.next(scene, from: book)
            desktop.showCompanion(line: line, pose: scene.pose)
            return
        }
        if !nowSilent,
           sample.idleSeconds >= CompanionDirector.typingGrace,
           director.canShowReviewBubble(on: now, calendar: calendar),
           let card = nextDueReviewCard?(now) {
            if desktop.showCompanion(line: "前两天聊过「\(card.topic)」，还记得大概是干嘛的吗？", pose: "idle") {
                director.recordReviewBubbleShown(on: now, calendar: calendar)
                onReviewPrompted?(card.id, now)
            }
        }
    }
}

enum CompanionFullscreen {
    /// True when a frontmost window covers the screen it sits on. This app's own window does not count.
    /// Window bounds and display bounds both use an upper-left origin.
    static func frontmostCoversScreen(screens: [CGRect]? = nil,
                                      frontmost: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
                                      ownBundle: String? = Bundle.main.bundleIdentifier,
                                      windows: [[String: Any]]? = nil) -> Bool {
        guard let app = frontmost, app.bundleIdentifier != ownBundle else { return false }
        let info = windows ?? (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]])
        guard let info else { return false }
        let displays = screens ?? displayBounds()
        return info.contains { item in
            guard (item[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (item[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = item[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"] else { return false }
            return covers(window: CGRect(x: x, y: y, width: width, height: height), screens: displays)
        }
    }

    static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// Picks the display with the largest overlap, then requires that overlap to fill the display.
    static func covers(window: CGRect, screens: [CGRect]) -> Bool {
        guard let screen = screens.max(by: { intersectionArea($0, window) < intersectionArea($1, window) }),
              intersectionArea(screen, window) > 0 else { return false }
        let overlap = window.intersection(screen)
        return overlap.width >= screen.width - 8 && overlap.height >= screen.height - 40
    }

    static func covers(window: CGRect, screen: CGRect) -> Bool {
        covers(window: window, screens: [screen])
    }

    private static func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = a.intersection(b)
        guard !overlap.isNull, !overlap.isInfinite else { return 0 }
        return overlap.width * overlap.height
    }
}
