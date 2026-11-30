import AppKit
import ApplicationServices

@MainActor
final class ContextMonitor: NSObject {
    struct Foreground {
        let bundleID: String?
        let pid: pid_t
        var bundleURL: URL? = nil
    }

    struct Snapshot: Equatable {
        var signal: PetContextSignal?
        var bundleID: String?
        var bundleURL: URL?
    }

    struct Sources {
        var foreground: () -> Foreground? = {
            NSWorkspace.shared.frontmostApplication.map {
                Foreground(bundleID: $0.bundleIdentifier, pid: $0.processIdentifier,
                           bundleURL: $0.bundleURL)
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
        var hasOnscreenWindows: (pid_t) -> Bool = { FrontmostWindows.hasOnscreenUserWindow(pid: $0) }
        var outputActiveForApp: (pid_t, String?) -> Bool = { pid, bundle in
            guard #available(macOS 14.2, *) else { return false }
            return AudioProcessProbe.isOutputActive(for: pid, bundleID: bundle)
        }
    }

    private let rules: AppContextRules
    private let sources: Sources
    private let onSignal: (PetContextSignal?) -> Void
    private var polling: Task<Void, Never>?
    private var running = false
    private var lastSignal: PetContextSignal?
    private var lastIdentity: String?
    private var lastForeign: Foreground?
    private var audioSuppressed = false
    private(set) var lastSnapshot = Snapshot()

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
        polling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                self?.refreshForeground()
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        polling?.cancel()
        polling = nil
    }

    func suppressAudio(_ suppressed: Bool) {
        audioSuppressed = suppressed
    }

    func refreshForeground() {
        guard running else { return }
        let frontmost = resolvedForeground()
        guard let foreground = frontmost else {
            deliver(nil, identity: nil, foreground: nil)
            return
        }
        let identity = Self.identityKey(foreground)
        let category = AppContextRules.category(from: foreground.bundleURL)
        guard rules.isSupportedBrowser(foreground.bundleID) else {
            deliver(rules.appSignal(bundleID: foreground.bundleID, category: category), identity: identity,
                    foreground: foreground)
            return
        }
        guard sources.isTrusted() else {
            let watching = !audioSuppressed && sources.outputActiveForApp(foreground.pid, foreground.bundleID)
            deliver(watching ? .watchingVideo : nil, identity: identity, foreground: foreground)
            return
        }
        sampleBrowser(foreground, identity: identity)
    }

    @objc nonisolated private func frontmostDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.refreshForeground() }
    }

    private func resolvedForeground() -> Foreground? {
        let current = sources.foreground()
        if let current, rules.isDesktopShell(current.bundleID) {
            lastForeign = nil
            return nil
        }
        if let current, !rules.isOwnApp(current.bundleID) {
            guard sources.hasOnscreenWindows(current.pid) else {
                lastForeign = nil
                return nil
            }
            lastForeign = current
            return current
        }
        if let last = lastForeign, sources.hasOnscreenWindows(last.pid),
           !rules.isDesktopShell(last.bundleID), !rules.isOwnApp(last.bundleID) {
            return last
        }
        lastForeign = nil
        return nil
    }

    private func sampleBrowser(_ foreground: Foreground, identity: String) {
        guard let title = sources.windowTitle(foreground.pid) else {
            deliver(nil, identity: identity, foreground: foreground)
            return
        }
        // Only the classified enum leaves this scope. The title is never retained by the monitor.
        deliver(rules.browserSignal(title: title, idleSeconds: sources.idleSeconds(),
                                    audioActive: false), identity: identity, foreground: foreground)
    }

    private func deliver(_ signal: PetContextSignal?, identity: String?, foreground: Foreground?) {
        lastSnapshot = Snapshot(signal: signal, bundleID: foreground?.bundleID, bundleURL: foreground?.bundleURL)
        guard lastSignal != signal || lastIdentity != identity else { return }
        lastSignal = signal
        lastIdentity = identity
        onSignal(signal)
    }

    private static func identityKey(_ foreground: Foreground) -> String {
        "\(foreground.bundleID?.lowercased() ?? "")#\(foreground.pid)"
    }

    nonisolated private static func focusedTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        if let title = windowTitle(from: app, attribute: kAXFocusedWindowAttribute as String) {
            return title
        }
        return windowTitle(from: app, attribute: kAXMainWindowAttribute as String)
    }

    nonisolated private static func windowTitle(from app: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.15)
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else {
            return nil
        }
        let text = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    deinit { polling?.cancel() }
}

enum FrontmostWindows {
    static func hasOnscreenUserWindow(pid: pid_t) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        return raw.contains { info in
            guard let owner = info[kCGWindowOwnerPID as String] as? Int, owner == Int(pid) else { return false }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            return layer == 0 && alpha > 0.05
        }
    }
}
