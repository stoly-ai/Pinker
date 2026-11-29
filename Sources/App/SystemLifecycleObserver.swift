import AppKit
import ServiceManagement

@MainActor
final class SystemLifecycleObserver: NSObject {
    private enum PauseSource: Hashable {
        case session, lock, display, saver

        var reason: PetPauseReason {
            switch self {
            case .lock, .session: .screenLock
            case .display: .displaySleep
            case .saver: .screenSaver
            }
        }
    }

    private static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")
    private static let screensaverStarted = Notification.Name("com.apple.screensaver.didstart")
    private static let screensaverStopped = Notification.Name("com.apple.screensaver.didstop")

    private let events: (PetStateEvent) -> Void
    private let motionChanged: (Bool) -> Void
    private var activeSources: Set<PauseSource> = []
    private var observing = false

    init(events: @escaping (PetStateEvent) -> Void, motionChanged: @escaping (Bool) -> Void) {
        self.events = events
        self.motionChanged = motionChanged
    }

    func start() {
        guard !observing else { return }
        observing = true
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(notified), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(notified),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let distributed = DistributedNotificationCenter.default()
        for name in [Self.screenLocked, Self.screenUnlocked, Self.screensaverStarted, Self.screensaverStopped] {
            distributed.addObserver(self, selector: #selector(notified), name: name, object: nil,
                                    suspensionBehavior: .deliverImmediately)
        }
    }

    @objc nonisolated private func notified(_ notification: Notification) {
        let name = notification.name
        Task { @MainActor [weak self] in self?.receive(name) }
    }

    func receive(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.sessionDidResignActiveNotification: update(.session, true)
        case NSWorkspace.sessionDidBecomeActiveNotification: update(.session, false)
        case Self.screenLocked: update(.lock, true)
        case Self.screenUnlocked: update(.lock, false)
        case NSWorkspace.screensDidSleepNotification: update(.display, true)
        case NSWorkspace.screensDidWakeNotification: update(.display, false)
        case Self.screensaverStarted: update(.saver, true)
        case Self.screensaverStopped: update(.saver, false)
        case NSApplication.didChangeScreenParametersNotification: events(.displaysChanged)
        case NSWorkspace.accessibilityDisplayOptionsDidChangeNotification:
            motionChanged(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        default: break
        }
    }

    private func update(_ source: PauseSource, _ isPaused: Bool) {
        let changed = isPaused ? activeSources.insert(source).inserted : activeSources.remove(source) != nil
        if changed { events(.systemPauseChanged(reason: source.reason, isPaused: isPaused)) }
    }
}

@MainActor
struct LoginItemControl {
    var status: () -> SMAppService.Status = { SMAppService.mainApp.status }
    var register: () throws -> Void = { try SMAppService.mainApp.register() }
    var unregister: () throws -> Void = { try SMAppService.mainApp.unregister() }

    func setEnabled(_ enabled: Bool) throws {
        let current = status()
        let registered = current == .enabled || current == .requiresApproval
        guard registered != enabled else { return }
        if enabled { try register() }
        else { try unregister() }
    }
}
