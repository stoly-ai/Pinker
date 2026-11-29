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
    private var bookIdentity: String?
    private var silenced = false
    private var task: Task<Void, Never>?
    private let idleSeconds: () -> TimeInterval
    private let meeting: () -> Bool
    private let fullscreen: () -> Bool
    private let pace: () -> CompanionPace
    var onOpenChat: ((String) -> Void)?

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
                try? await Task.sleep(for: .seconds(5))
                self?.tick()
            }
        }
    }

    func reloadBook() {
        let directory = desktop.activePackDirectory
        let next = DialogueCatalog.book(forImported: directory)
        let identity = directory?.path ?? "fallback"
        if identity != bookIdentity {
            rotator.reset()
            bookIdentity = identity
        }
        book = next
    }

    func stop() { task?.cancel() }

    private func reactionLine(_ reaction: PetReaction) -> String? {
        reloadBook()
        switch reaction {
        case .wave, .surprised: return rotator.next(.click, from: book)
        case .happy: return rotator.next(.petting, from: book)
        case .landed, .returned: return nil
        }
    }

    private func tick() {
        reloadBook()
        let flags = desktop.companionSampleFlags()
        let sample = CompanionSample(
            now: Date(), idleSeconds: idleSeconds(), activity: flags.activity,
            fullscreen: fullscreen(), hidden: flags.hidden, paused: flags.paused,
            meeting: meeting(), pace: pace()
        )
        let nowSilent = sample.pace == .off || sample.meeting || sample.fullscreen || sample.hidden || sample.paused
        if nowSilent, !silenced { desktop.dismissCompanion() }
        silenced = nowSilent
        guard let scene = director.tick(sample) else { return }
        let line = rotator.next(scene, from: book)
        desktop.showCompanion(line: line, pose: scene.pose)
    }
}

enum CompanionFullscreen {
    /// True when a frontmost window covers the screen it sits on. This app's own window does not count.
    static func frontmostCoversScreen(screens: [NSScreen] = NSScreen.screens,
                                      frontmost: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
                                      ownBundle: String? = Bundle.main.bundleIdentifier,
                                      windows: [[String: Any]]? = nil) -> Bool {
        guard let app = frontmost, app.bundleIdentifier != ownBundle else { return false }
        let info = windows ?? (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]])
        guard let info else { return false }
        return info.contains { item in
            guard (item[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (item[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = item[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"] else { return false }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            guard let screen = screens.first(where: { $0.frame.intersects(rect) })
                    ?? screens.max(by: { $0.frame.intersection(rect).width * $0.frame.intersection(rect).height
                        < $1.frame.intersection(rect).width * $1.frame.intersection(rect).height })
            else { return false }
            return covers(window: rect, screen: screen.frame)
        }
    }

    static func covers(window: CGRect, screen: CGRect) -> Bool {
        window.width >= screen.width - 8 && window.height >= screen.height - 40
            && window.intersects(screen)
    }
}
