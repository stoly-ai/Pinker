import AppKit

/// 划词后在鼠标下方弹出的苹果风半透明毛玻璃胶囊「✨ 问问 Pinker」。
final class AskPinkerPillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var onAsk: ((String) -> Void)?

    private let chrome: NSView
    private let hoverContainer = PillHoverView(frame: .zero)
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "问问 Pinker")
    private var selectedText = ""
    private var dismissTask: Task<Void, Never>?
    private var hovering = false

    private let pillSize = NSSize(width: 118, height: 32)

    init() {
        chrome = PetGlassChrome.make(cornerRadius: 16)
        super.init(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 118, height: 32)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        contentView = chrome
        PetGlassChrome.embed(hoverContainer, in: chrome)

        if let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Pinker") {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            iconView.image = symbol.withSymbolConfiguration(config)
            iconView.contentTintColor = .controlAccentColor
        }
        iconView.frame = NSRect(x: 12, y: 8, width: 16, height: 16)

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .left
        titleLabel.frame = NSRect(x: 32, y: 7, width: 76, height: 18)

        hoverContainer.addSubview(iconView)
        hoverContainer.addSubview(titleLabel)
        hoverContainer.onHover = { [weak self] inside in
            self?.handleHover(inside)
        }
        hoverContainer.onClick = { [weak self] in
            self?.triggerAsk()
        }
    }

    func present(text: String, near screenPoint: NSPoint) {
        dismissTask?.cancel()
        selectedText = text
        hovering = false

        let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rawX = screenPoint.x - pillSize.width / 2
        let rawY = screenPoint.y - pillSize.height - 12
        let x = min(max(bounds.minX + 8, rawX), bounds.maxX - pillSize.width - 8)
        let y: CGFloat
        if rawY >= bounds.minY + 8 {
            y = rawY
        } else {
            y = min(bounds.maxY - pillSize.height - 8, screenPoint.y + 14)
        }

        setFrame(NSRect(origin: NSPoint(x: x, y: y), size: pillSize), display: true)
        chrome.frame = NSRect(origin: .zero, size: pillSize)
        hoverContainer.frame = chrome.bounds

        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            animator().alphaValue = 1
        }
        scheduleAutoDismiss()
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        selectedText = ""
        hovering = false
        orderOut(nil)
    }

    private func handleHover(_ inside: Bool) {
        hovering = inside
        if inside {
            dismissTask?.cancel()
            dismissTask = nil
        } else {
            scheduleAutoDismiss(seconds: 3.0)
        }
    }

    private func scheduleAutoDismiss(seconds: TimeInterval = 5.5) {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.hovering else { return }
            self.dismiss()
        }
    }

    private func triggerAsk() {
        let text = selectedText
        dismiss()
        guard !text.isEmpty else { return }
        onAsk?(text)
    }
}

private final class PillHoverView: NSView {
    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }
}
