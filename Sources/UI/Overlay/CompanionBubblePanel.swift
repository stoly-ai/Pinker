import AppKit

/// A short line above the pet. It never takes keyboard focus, fades after a few seconds, and pauses while hovered.
final class CompanionBubblePanel: NSPanel {
    var onActivate: ((String) -> Void)?
    private let label = NSTextField(wrappingLabelWithString: "")
    private var text = ""
    private var hideAt: Date?
    private var hovering = false
    private var timer: Timer?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 240, height: 48),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = HoverView(frame: NSRect(x: 0, y: 0, width: 240, height: 48))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.94).cgColor
        view.layer?.cornerRadius = 12
        view.onHover = { [weak self] inside in self?.setHovering(inside) }
        view.onClick = { [weak self] in self?.activate() }
        contentView = view
        label.isEditable = false
        label.isSelectable = false
        label.isBezeled = false
        label.drawsBackground = false
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 3
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        view.addSubview(label)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func present(_ text: String, above pet: CGRect, in bounds: CGRect, seconds: TimeInterval) {
        self.text = text
        label.stringValue = text
        let width = min(280, max(140, label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 260, height: 80)).width ?? 180) + 24)
        let height = min(84, max(40, label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - 20, height: 90)).height ?? 20) + 16)
        var frame = NSRect(x: pet.midX - width / 2, y: pet.maxY + 6, width: width, height: height)
        frame.origin.x = min(max(frame.minX, bounds.minX + 4), bounds.maxX - width - 4)
        if frame.maxY > bounds.maxY { frame.origin.y = pet.minY - height - 6 }
        setFrame(frame, display: true)
        label.frame = NSRect(x: 10, y: 8, width: width - 20, height: height - 16)
        alphaValue = 1
        orderFrontRegardless()
        hideAt = Date().addingTimeInterval(seconds)
        arm()
    }

    private func setHovering(_ inside: Bool) {
        hovering = inside
        if inside { alphaValue = 1 }
    }

    func performClick() { activate() }

    private func activate() {
        let line = text
        timer?.invalidate()
        orderOut(nil)
        onActivate?(line)
    }

    private func arm() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        guard let hideAt else { return }
        if hovering { return }
        guard Date() >= hideAt else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self, !self.hovering, self.alphaValue < 0.05 else { return }
            self.orderOut(nil)
        }
        timer?.invalidate()
    }

    override func orderOut(_ sender: Any?) {
        timer?.invalidate()
        timer = nil
        super.orderOut(sender)
    }
}

private final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func mouseUp(with event: NSEvent) { onClick?() }
}
