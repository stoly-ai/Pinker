import AppKit
import ApplicationServices
import Foundation

@MainActor
protocol TextSelectionMonitoring: AnyObject {
    var onSelectionDetected: ((_ text: String, _ anchorPoint: NSPoint) -> Void)? { get set }
    var onSelectionCleared: (() -> Void)? { get set }
    func start()
    func stop()
    func readCurrentSelection() -> String?
}

/// 监听全局划词动作（拖拽选字 / 双击选词），通过 macOS Accessibility 读取当前选中文本。
@MainActor
final class AccessibilitySelectionMonitor: TextSelectionMonitoring {
    var onSelectionDetected: ((_ text: String, _ anchorPoint: NSPoint) -> Void)?
    var onSelectionCleared: (() -> Void)?

    private var downMonitor: Any?
    private var upMonitor: Any?
    private var dismissMonitor: Any?
    private var mouseDownLocation: NSPoint?
    private var pendingReadTask: Task<Void, Never>?

    func start() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard downMonitor == nil else { return }

        downMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleMouseDown(at: point)
            }
        }

        upMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            let point = NSEvent.mouseLocation
            let clicks = event.clickCount
            Task { @MainActor [weak self] in
                self?.handleMouseUp(at: point, clickCount: clicks)
            }
        }

        dismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .scrollWheel, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pendingReadTask?.cancel()
                self?.onSelectionCleared?()
            }
        }
    }

    func stop() {
        pendingReadTask?.cancel()
        pendingReadTask = nil
        if let downMonitor {
            NSEvent.removeMonitor(downMonitor)
            self.downMonitor = nil
        }
        if let upMonitor {
            NSEvent.removeMonitor(upMonitor)
            self.upMonitor = nil
        }
        if let dismissMonitor {
            NSEvent.removeMonitor(dismissMonitor)
            self.dismissMonitor = nil
        }
        mouseDownLocation = nil
    }

    func readCurrentSelection() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success, let focusedRef else { return nil }
        // swiftlint:disable:next force_cast
        let focusedElement = focusedRef as! AXUIElement

        var selectedRef: CFTypeRef?
        let textErr = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedRef
        )
        guard textErr == .success, let raw = selectedRef as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 4000 else { return nil }
        return trimmed
    }

    private func handleMouseDown(at point: NSPoint) {
        pendingReadTask?.cancel()
        if isInsideOwnWindow(point) {
            mouseDownLocation = nil
            return
        }
        mouseDownLocation = point
        onSelectionCleared?()
    }

    private func handleMouseUp(at point: NSPoint, clickCount: Int) {
        defer { mouseDownLocation = nil }
        guard !isInsideOwnWindow(point) else { return }

        let draggedEnough: Bool
        if let start = mouseDownLocation {
            let dx = point.x - start.x
            let dy = point.y - start.y
            draggedEnough = hypot(dx, dy) >= 8
        } else {
            draggedEnough = false
        }

        guard draggedEnough || clickCount >= 2 else { return }

        pendingReadTask?.cancel()
        pendingReadTask = Task { @MainActor [weak self] in
            // 留 70ms 给前台应用完成选区更新
            try? await Task.sleep(for: .milliseconds(70))
            guard let self, !Task.isCancelled else { return }
            guard let text = self.readCurrentSelection() else { return }
            self.onSelectionDetected?(text, point)
        }
    }

    private func isInsideOwnWindow(_ screenPoint: NSPoint) -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
    }
}
