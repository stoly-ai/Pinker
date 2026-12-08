import AppKit
import CoreGraphics

struct ScreenSelectionResult: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    /// 显示器局部坐标（左上角为原点，单位为逻辑点 pt），可直接传给 ScreenCaptureKit sourceRect。
    let displayLocalRect: CGRect
    /// 对应显示器的缩放因子（如 2.0）。
    let scaleFactor: CGFloat
}

@MainActor
protocol ScreenRegionSelecting: AnyObject {
    func selectRegion() async -> ScreenSelectionResult?
    func cancel()
}

/// 覆盖全部显示器的半透明框选遮罩控制器，支持跨多屏与 Retina 缩放。
@MainActor
final class ScreenSelectionOverlayController: ScreenRegionSelecting {
    private var panels: [SelectionOverlayPanel] = []
    private var continuation: CheckedContinuation<ScreenSelectionResult?, Never>?
    private var keyMonitor: Any?
    private var pushedCursor = false

    func selectRegion() async -> ScreenSelectionResult? {
        cancel()
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.presentOverlays()
        }
    }

    func cancel() {
        finish(with: nil)
    }

    private func presentOverlays() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            finish(with: nil)
            return
        }

        NSCursor.crosshair.push()
        pushedCursor = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.finish(with: nil)
                return nil
            }
            return event
        }

        var created: [SelectionOverlayPanel] = []
        for screen in screens {
            let panel = SelectionOverlayPanel(screen: screen)
            panel.onComplete = { [weak self] result in
                self?.finish(with: result)
            }
            panel.onCancel = { [weak self] in
                self?.finish(with: nil)
            }
            panel.orderFrontRegardless()
            created.append(panel)
        }
        panels = created

        // 让鼠标所在屏幕的遮罩成为 key window，以便立即响应 Esc 键。
        let mouseLocation = NSEvent.mouseLocation
        let activePanel = created.first(where: { $0.frame.contains(mouseLocation) }) ?? created.first
        NSApp.activate(ignoringOtherApps: true)
        activePanel?.makeKeyAndOrderFront(nil)
    }

    private func finish(with result: ScreenSelectionResult?) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if pushedCursor {
            NSCursor.pop()
            pushedCursor = false
        }
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()

        if let continuation {
            self.continuation = nil
            continuation.resume(returning: result)
        }
    }
}

private final class SelectionOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onComplete: ((ScreenSelectionResult) -> Void)?
    var onCancel: (() -> Void)?

    private let targetScreen: NSScreen
    private let canvasView: SelectionCanvasView

    init(screen: NSScreen) {
        self.targetScreen = screen
        self.canvasView = SelectionCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        acceptsMouseMovedEvents = true

        contentView = canvasView
        canvasView.onFinishSelection = { [weak self] viewRect in
            self?.handleSelection(viewRect)
        }
        canvasView.onCancel = { [weak self] in
            self?.onCancel?()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    private func handleSelection(_ viewRect: CGRect) {
        // 忽略极小的误触点击（小于 8×8 pt）
        guard viewRect.width >= 8, viewRect.height >= 8 else {
            onCancel?()
            return
        }
        guard let screenNumber = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            onCancel?()
            return
        }
        let displayID = CGDirectDisplayID(screenNumber.uint32Value)
        let screenHeight = targetScreen.frame.height
        // 将 AppKit 视图局部坐标（左下原点）转换为 ScreenCaptureKit 所需的显示器局部坐标（左上原点）。
        let topLeftY = max(0, screenHeight - viewRect.maxY)
        let clampedRect = CGRect(
            x: max(0, viewRect.minX),
            y: topLeftY,
            width: min(viewRect.width, targetScreen.frame.width - max(0, viewRect.minX)),
            height: min(viewRect.height, screenHeight - topLeftY)
        )
        let result = ScreenSelectionResult(
            displayID: displayID,
            displayLocalRect: clampedRect,
            scaleFactor: max(1, targetScreen.backingScaleFactor)
        )
        onComplete?(result)
    }
}

private final class SelectionCanvasView: NSView {
    var onFinishSelection: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        startPoint = point
        currentPoint = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard startPoint != nil else { return }
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = startPoint else { return }
        let end = convert(event.locationInWindow, from: nil)
        startPoint = nil
        currentPoint = nil
        let rect = normalizedRect(from: start, to: end)
        onFinishSelection?(rect)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 全屏半透明暗色遮罩
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.fill(bounds)

        if let start = startPoint, let current = currentPoint {
            let selection = normalizedRect(from: start, to: current)
            guard selection.width > 1, selection.height > 1 else { return }

            // 选区内挖空保持原画面清晰
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.fill(selection)
            ctx.restoreGState()

            // 选区边框
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(selection.insetBy(dx: 0.75, dy: 0.75))

            // 尺寸角标
            drawSizeBadge(for: selection)
        } else {
            drawHintBanner()
        }
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }

    private func drawSizeBadge(for selection: CGRect) {
        let text = "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let badgeW = size.width + 12
        let badgeH = size.height + 6
        let badgeX = min(max(8, selection.minX), bounds.width - badgeW - 8)
        let preferredY = selection.maxY + 6
        let badgeY = preferredY + badgeH <= bounds.height - 8 ? preferredY : max(8, selection.minY - badgeH - 6)
        let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

        let path = NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5)
        NSColor.black.withAlphaComponent(0.72).setFill()
        path.fill()
        (text as NSString).draw(
            at: CGPoint(x: badgeRect.minX + 6, y: badgeRect.minY + 3),
            withAttributes: attrs
        )
    }

    private func drawHintBanner() {
        let text = "拖动框选需要翻译的区域 · 按 Esc 或右键取消"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 16
        let padY: CGFloat = 8
        let rect = CGRect(
            x: (bounds.width - size.width) / 2 - padX,
            y: bounds.height - 64,
            width: size.width + padX * 2,
            height: size.height + padY * 2
        )
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.68).setFill()
        path.fill()
        (text as NSString).draw(
            at: CGPoint(x: rect.minX + padX, y: rect.minY + padY),
            withAttributes: attrs
        )
    }
}
