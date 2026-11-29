import AppKit
import ApplicationServices
import Foundation

/// Polls idle time and app category, then asks the pet to show one local line.
@MainActor
final class CompanionScheduler {
    private let desktop: PetDesktopController
    private var director = CompanionDirector()
    private var rotator = DialogueRotator()
    private var book = DialogueBook.fallback
    private var task: Task<Void, Never>?
    private let idleSeconds: () -> TimeInterval
    private let meeting: () -> Bool
    private let fullscreen: () -> Bool
    private let pace: () -> CompanionPace
    var onOpenChat: ((String) -> Void)?

    init(desktop: PetDesktopController,
         idleSeconds: @escaping () -> TimeInterval = {
             CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                     eventType: CGEventType(rawValue: UInt32.max)!)
         },
         meeting: @escaping () -> Bool = { MeetingOccupancy.live.isMeeting() },
         fullscreen: @escaping () -> Bool = { CompanionFullscreen.frontmostCoversScreen() },
         pace: @escaping () -> CompanionPace) {
        self.desktop = desktop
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
        if let directory = desktop.activePackDirectory, let loaded = DialogueCatalog.load(from: directory) {
            book = loaded
        } else {
            book = DialogueCatalog.bundled()
        }
    }

    func stop() { task?.cancel() }

    private func reactionLine(_ reaction: PetReaction) -> String? {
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
        guard let scene = director.tick(sample) else { return }
        let line = rotator.next(scene, from: book)
        desktop.showCompanion(line: line, pose: scene.pose)
    }
}

enum CompanionFullscreen {
    /// True when the frontmost app's window covers the screen. This app's own window does not count.
    static func frontmostCoversScreen() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier,
              let screen = NSScreen.main else { return false }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let screenFrame = screen.frame
        return info.contains { item in
            guard (item[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (item[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = item[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = bounds["Width"], let height = bounds["Height"] else { return false }
            return width >= screenFrame.width - 8 && height >= screenFrame.height - 40
        }
    }
}
