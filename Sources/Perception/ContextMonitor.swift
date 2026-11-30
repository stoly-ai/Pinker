import AppKit
import ApplicationServices

@MainActor
final class AccessibilityStatus: ObservableObject {
    static let shared = AccessibilityStatus()
    @Published private(set) var isTrusted: Bool = AXIsProcessTrusted()
    private var activeObserver: NSObjectProtocol?

    private init() {
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func refresh() {
        isTrusted = AXIsProcessTrusted()
    }

    func requestAndOpenSettings() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refresh()
    }
}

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
        var outputActiveForApp: (_ pid: pid_t, _ bundleID: String?) -> Bool = { pid, bundleID in
            guard #available(macOS 14.2, *), let sample = try? AudioProcessProbe.snapshot() else { return false }
            if sample.activeOutputPIDs.contains(pid) { return true }
            if let id = bundleID?.lowercased(), sample.activeOutputBundleIDs.contains(id) { return true }
            return false
        }
        var activeOutputBundleIDs: () -> Set<String> = {
            guard #available(macOS 14.2, *), let sample = try? AudioProcessProbe.snapshot() else { return [] }
            return sample.activeOutputBundleIDs
        }
        var isMeeting: () -> Bool = { MeetingOccupancy.live.isMeeting() }
    }

    private let rules: AppContextRules
    private let sources: Sources
    private let onSignal: (PetContextSignal?) -> Void
    private var browserSampling: Task<Void, Never>?
    private var running = false
    private var lastSignal: PetContextSignal?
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
        browserSampling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                guard let self, self.running else { return }
                self.refreshForeground()
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        browserSampling?.cancel()
        browserSampling = nil
    }

    func suppressAudio(_ suppressed: Bool) {
        guard audioSuppressed != suppressed else { return }
        audioSuppressed = suppressed
        refreshForeground()
    }

    func refreshForeground() {
        guard running else { return }
        let frontmost = resolvedForeground()
        guard let foreground = frontmost else {
            deliver(backgroundMusicSignal(), foreground: nil)
            return
        }
        guard rules.isSupportedBrowser(foreground.bundleID) else {
            let category = AppContextRules.category(from: foreground.bundleURL)
            let signal = rules.appSignal(bundleID: foreground.bundleID, category: category)
                ?? backgroundMusicSignal()
            deliver(signal, foreground: foreground)
            return
        }
        guard sources.isTrusted() else {
            let fallback = browserAudioFallback(foreground) ?? backgroundMusicSignal()
            deliver(fallback, foreground: foreground)
            return
        }
        sampleBrowser(foreground)
    }

    private func browserAudioFallback(_ foreground: Foreground) -> PetContextSignal? {
        guard !audioSuppressed, !sources.isMeeting() else { return nil }
        guard sources.outputActiveForApp(foreground.pid, foreground.bundleID) else { return nil }
        return .watchingVideo
    }

    @objc nonisolated private func frontmostDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.refreshForeground() }
    }

    private func resolvedForeground() -> Foreground? {
        guard let current = sources.foreground() else {
            lastForeign = nil
            return nil
        }
        if rules.isDesktopShell(current.bundleID) {
            lastForeign = nil
            return nil
        }
        if rules.isOwnApp(current.bundleID) {
            return lastForeign
        }
        lastForeign = current
        return current
    }

    private func sampleBrowser(_ foreground: Foreground) {
        let audioActive = !audioSuppressed && sources.outputActiveForApp(foreground.pid, foreground.bundleID)
        let isMeeting = sources.isMeeting()
        let signal: PetContextSignal?
        if let title = sources.windowTitle(foreground.pid) {
            // Only the classified enum leaves this scope. The title is never retained by the monitor.
            signal = rules.browserSignal(
                title: title,
                idleSeconds: sources.idleSeconds(),
                audioActive: audioActive,
                isMeeting: isMeeting
            )
        } else if !isMeeting, audioActive {
            signal = .watchingVideo
        } else {
            signal = nil
        }
        deliver(signal ?? backgroundMusicSignal(), foreground: foreground)
    }

    private func backgroundMusicSignal() -> PetContextSignal? {
        guard !audioSuppressed else { return nil }
        let activeBundles = sources.activeOutputBundleIDs()
        return activeBundles.contains(where: { rules.music.contains($0.lowercased()) }) ? .listeningToMusic : nil
    }

    private func deliver(_ signal: PetContextSignal?, foreground: Foreground?) {
        let snapshot = Snapshot(signal: signal, bundleID: foreground?.bundleID, bundleURL: foreground?.bundleURL)
        guard lastSnapshot != snapshot else { return }
        lastSnapshot = snapshot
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
