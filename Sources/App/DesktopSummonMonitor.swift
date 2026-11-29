import AppKit
import ApplicationServices

enum DesktopSummonProbe {
    static let finderBundle = "com.apple.finder"
    static let blockedRoles: Set<String> = [
        "AXImage", "AXIcon", "AXButton", "AXTextField", "AXTextArea",
        "AXLink", "AXCheckBox", "AXMenuItem", "AXStaticText", "AXMenu"
    ]

    static func allowsSummon(enabled: Bool, petVisible: Bool, frontmostBundle: String?, ownPID: pid_t,
                             quartzPoint: CGPoint, windows: [[String: Any]], axRole: String?) -> Bool {
        guard enabled, petVisible, frontmostBundle?.lowercased() == finderBundle else { return false }
        guard let axRole, !blockedRoles.contains(axRole) else { return false }
        return !layerZeroWindowContains(quartzPoint, windows: windows, excluding: ownPID)
    }

    static func layerZeroWindowContains(_ point: CGPoint, windows: [[String: Any]], excluding pid: pid_t) -> Bool {
        windows.contains { item in
            guard windowLayer(item) == 0, ownerPID(item) != pid, let frame = windowRect(item) else { return false }
            return frame.contains(point)
        }
    }

    private static func windowLayer(_ item: [String: Any]) -> Int? {
        if let value = item[kCGWindowLayer as String] as? Int { return value }
        if let value = item[kCGWindowLayer as String] as? NSNumber { return value.intValue }
        return nil
    }

    private static func ownerPID(_ item: [String: Any]) -> pid_t? {
        if let value = item[kCGWindowOwnerPID as String] as? pid_t { return value }
        if let value = item[kCGWindowOwnerPID as String] as? Int { return pid_t(value) }
        if let value = item[kCGWindowOwnerPID as String] as? NSNumber { return value.int32Value }
        return nil
    }

    private static func windowRect(_ item: [String: Any]) -> CGRect? {
        guard let bounds = item[kCGWindowBounds as String] as? [String: Any],
              let x = number(bounds["X"]), let y = number(bounds["Y"]),
              let width = number(bounds["Width"]), let height = number(bounds["Height"]) else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func number(_ value: Any?) -> CGFloat? {
        if let value = value as? CGFloat { return value }
        if let value = value as? Double { return CGFloat(value) }
        if let value = value as? NSNumber { return CGFloat(truncating: value) }
        return nil
    }

    /// Flip Cocoa global points into Quartz using the primary display (origin 0,0 / menu bar).
    static func quartzPoint(from cocoa: CGPoint, primary: CGRect) -> CGPoint {
        CGPoint(x: cocoa.x, y: primary.maxY - cocoa.y)
    }

    static func screen(containing cocoa: CGPoint, screens: [CGRect]) -> CGRect? {
        screens.first(where: { $0.contains(cocoa) })
    }

    static func role(at quartz: CGPoint) -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(quartz.x), Float(quartz.y), &element) == .success,
              let element else { return nil }
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success else {
            return nil
        }
        return role as? String
    }
}

/// Global double-click on the Finder desktop. Fail closed without Accessibility, and ignore layer-0 windows.
@MainActor
final class DesktopSummonMonitor {
    nonisolated(unsafe) private var monitor: Any?
    var enabled: () -> Bool
    var petVisible: () -> Bool
    var frontmostBundle: () -> String?
    var windows: () -> [[String: Any]]
    var axRole: (CGPoint) -> String?
    var screens: () -> [CGRect]
    var ownPID: pid_t
    var onSummon: (CGPoint) -> Void
    var isListening: Bool { monitor != nil }

    init(enabled: @escaping () -> Bool,
         petVisible: @escaping () -> Bool = { true },
         frontmostBundle: @escaping () -> String? = {
             NSWorkspace.shared.frontmostApplication?.bundleIdentifier
         },
         windows: @escaping () -> [[String: Any]] = {
             (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
         },
         axRole: @escaping (CGPoint) -> String? = { DesktopSummonProbe.role(at: $0) },
         screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.frame) },
         ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
         onSummon: @escaping (CGPoint) -> Void) {
        self.enabled = enabled
        self.petVisible = petVisible
        self.frontmostBundle = frontmostBundle
        self.windows = windows
        self.axRole = axRole
        self.screens = screens
        self.ownPID = ownPID
        self.onSummon = onSummon
    }

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    nonisolated func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func handle(clickCount: Int, cocoaPoint: CGPoint) {
        guard clickCount == 2 else { return }
        let displays = screens()
        let primary = displays.first(where: { $0.origin == .zero }) ?? displays.first ?? .zero
        guard DesktopSummonProbe.screen(containing: cocoaPoint, screens: displays) != nil else { return }
        let quartz = DesktopSummonProbe.quartzPoint(from: cocoaPoint, primary: primary)
        guard DesktopSummonProbe.allowsSummon(
            enabled: enabled(), petVisible: petVisible(), frontmostBundle: frontmostBundle(),
            ownPID: ownPID, quartzPoint: quartz, windows: windows(), axRole: axRole(quartz)
        ) else { return }
        onSummon(cocoaPoint)
    }

    private func handle(_ event: NSEvent) {
        handle(clickCount: event.clickCount, cocoaPoint: event.locationInWindow)
    }
}
