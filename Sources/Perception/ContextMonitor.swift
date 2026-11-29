import AppKit
import ApplicationServices

@MainActor
final class ContextMonitor: NSObject {
    struct Foreground {
        let bundleID: String?
        let pid: pid_t
    }

    struct Sources {
        var foreground: () -> Foreground? = {
            NSWorkspace.shared.frontmostApplication.map {
                Foreground(bundleID: $0.bundleIdentifier, pid: $0.processIdentifier)
            }
        }
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        var windowTitle: (pid_t) -> String? = ContextMonitor.focusedTitle
        var idleSeconds: () -> TimeInterval = {
            CGEventSource.secondsSinceLastEventType(
                .combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!
            )
        }
        var externalAudio: () -> Bool = {
            guard #available(macOS 14.2, *), let sample = try? AudioProcessProbe.snapshot() else { return false }
            return sample.activeOutputCount > (sample.ownOutputActive ? 1 : 0)
        }
    }

    private let rules: AppContextRules
    private let sources: Sources
    private let onSignal: (PetContextSignal?) -> Void
    private var browserSampling: Task<Void, Never>?
    private var running = false
    private var lastSignal: PetContextSignal?
    private var audioSuppressed = false

    init(rules: AppContextRules = .init(), sources: Sources = .init(),
         onSignal: @escaping (PetContextSignal?) -> Void) {
        self.rules = rules
        self.sources = sources
        self.onSignal = onSignal
    }

    func start() {
        guard !running else { return }
        running = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontmostDidChange), name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        refreshForeground()
    }

    func stop() {
        guard running else { return }
        running = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        browserSampling?.cancel()
        browserSampling = nil
    }

    func suppressAudio(_ suppressed: Bool) {
        audioSuppressed = suppressed
    }

    func refreshForeground() {
        guard running else { return }
        browserSampling?.cancel()
        browserSampling = nil
        let frontmost = sources.foreground()
        guard let foreground = frontmost, rules.isSupportedBrowser(foreground.bundleID) else {
            deliver(rules.appSignal(bundleID: frontmost?.bundleID))
            return
        }
        guard sources.isTrusted() else {
            deliver(nil)
            return
        }
        sampleBrowser(foreground)
        let browserPID = foreground.pid
        browserSampling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                guard let self, self.running, let current = self.sources.foreground(),
                      current.pid == browserPID, self.rules.isSupportedBrowser(current.bundleID) else { return }
                guard self.sources.isTrusted() else {
                    self.deliver(nil)
                    return
                }
                self.sampleBrowser(current)
            }
        }
    }

    @objc nonisolated private func frontmostDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.refreshForeground() }
    }

    private func sampleBrowser(_ foreground: Foreground) {
        guard let title = sources.windowTitle(foreground.pid) else {
            deliver(nil)
            return
        }
        // Only the classified enum leaves this scope. The title is never retained by the monitor.
        deliver(rules.browserSignal(title: title, idleSeconds: sources.idleSeconds(),
                                    audioActive: !audioSuppressed && sources.externalAudio()))
    }

    private func deliver(_ signal: PetContextSignal?) {
        guard lastSignal != signal else { return }
        lastSignal = signal
        onSignal(signal)
    }

    nonisolated private static func focusedTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.15)
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else {
            return nil
        }
        return title as? String
    }

    deinit { browserSampling?.cancel() }
}
