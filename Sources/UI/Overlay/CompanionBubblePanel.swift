import AppKit

/// A short line above the pet. It never takes keyboard focus, fades after a few seconds, and pauses while hovered.
final class CompanionBubblePanel: NSPanel {
    var onActivate: ((String) -> Void)?
    private let label = NSTextField(wrappingLabelWithString: "")
    private var text = ""
    private var hideAt: Date?
    private var remaining: TimeInterval = 0
    private var hovering = false
    private var fading = false
    private var generation = 0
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
        generation += 1
        clearState()
        self.text = text
        remaining = seconds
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

    /// Test helper: remaining fade seconds, or nil when hidden.
    var remainingFade: TimeInterval? {
        guard isVisible else { return nil }
        if hovering { return remaining }
        guard let hideAt else { return remaining }
        return max(0, hideAt.timeIntervalSinceNow)
    }

    func setHoveringForTests(_ inside: Bool) { setHovering(inside) }
    var displayedLine: String? { isVisible ? text : nil }
    var isFadingForTests: Bool { fading }

    func beginFadeForTests() {
        hideAt = Date().addingTimeInterval(-1)
        tick()
    }

    private func setHovering(_ inside: Bool) {
        if inside {
            generation += 1
            if fading {
                remaining = max(0.2, remaining)
            } else if let hideAt {
                remaining = max(0, hideAt.timeIntervalSinceNow)
            }
            hovering = true
            fading = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                animator().alphaValue = 1
            }
            hideAt = nil
        } else if hovering {
            hovering = false
            hideAt = Date().addingTimeInterval(max(0.2, remaining))
            arm()
        }
    }

    func performClick() { activate() }

    private func activate() {
        let line = text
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
        guard !hovering, let hideAt, Date() >= hideAt else { return }
        generation += 1
        let token = generation
        fading = true
        timer?.invalidate()
        timer = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self, self.generation == token, !self.hovering else { return }
            self.orderOut(nil)
        }
    }

    override func orderOut(_ sender: Any?) {
        clearState()
        super.orderOut(sender)
    }

    private func clearState() {
        timer?.invalidate()
        timer = nil
        hideAt = nil
        remaining = 0
        hovering = false
        fading = false
        text = ""
        alphaValue = 1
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
