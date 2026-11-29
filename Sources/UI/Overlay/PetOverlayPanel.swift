import AppKit

final class PetOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let petView: PetPointerView
    private var pack: PetPack?
    private var animationAllowed = true
    private var presentation = PixelSpriteLayerView.Placement.desktop

    var onEvent: ((PetStateEvent) -> Void)? {
        get { petView.onEvent }
        set { petView.onEvent = newValue }
    }

    var onDragGrab: ((CGPoint) -> Void)? {
        get { petView.onDragGrab }
        set { petView.onDragGrab = newValue }
    }

    var onDoubleClick: (() -> Void)? {
        get { petView.onDoubleClick }
        set { petView.onDoubleClick = newValue }
    }

    init(pack: PetPack? = nil) {
        petView = PetPointerView(frame: NSRect(origin: .zero, size: PetWindowGeometry.desktopSize))
        super.init(contentRect: petView.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        sharingType = .readOnly
        contentView = petView

        if let available = pack ?? (try? PetPackLoader.bundled()) { install(available) }
        if let bounds = NSScreen.main?.visibleFrame {
            setFrameOrigin(PetWindowGeometry.defaultOrigin(in: bounds))
        }
    }

    func install(_ pack: PetPack) {
        self.pack = pack
        petView.sprite.install(pack)
    }

    func play(_ action: PetAction, facingRight: Bool = false, reaction: PetStandardAction? = nil,
              stateName: String? = nil, immediate: Bool = false) {
        petView.sprite.play(action, facingRight: facingRight, reaction: reaction, stateName: stateName,
                            immediate: immediate, placement: presentation)
    }

    func setPlacement(_ placement: PixelSpriteLayerView.Placement, frame: CGRect) {
        presentation = placement
        petView.isDocked = placement != .desktop
        if case .edge(_, peeking: false) = placement { animationAllowed = false }
        else { animationAllowed = true }
        if self.frame != frame { setFrame(frame, display: true) }
        petView.sprite.setPlaying(isVisible && animationAllowed)
    }

    func setReduceMotion(_ reduce: Bool) { petView.sprite.setReduceMotion(reduce) }

    func cancelGesture() { petView.cancelGesture() }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        petView.sprite.setPlaying(animationAllowed)
    }

    override func orderOut(_ sender: Any?) {
        petView.sprite.setPlaying(false)
        cancelGesture()
        super.orderOut(sender)
    }

    // M0 diagnostic only. The production focus switch hides the window with orderOut.
    func applyingCaptureExclusion(_ enabled: Bool) -> PetOverlayPanel {
        let requested: SharingType = enabled ? .none : .readOnly
        sharingType = requested
        guard sharingType != requested else { return self }

        let replacement = PetOverlayPanel(pack: pack)
        replacement.sharingType = requested
        replacement.setFrameOrigin(frame.origin)
        if isVisible {
            orderOut(nil)
            replacement.orderFrontRegardless()
        }
        return replacement
    }
}

private final class PetPointerView: NSView {
    let sprite: PixelSpriteLayerView
    var onEvent: ((PetStateEvent) -> Void)?
    var onDragGrab: ((CGPoint) -> Void)?
    var onDoubleClick: (() -> Void)?
    var isDocked = false

    private var gesture: PetPointerGesture?
    private var downPoint: CGPoint?

    override init(frame frameRect: NSRect) {
        sprite = PixelSpriteLayerView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        sprite.autoresizingMask = [.width, .height]
        addSubview(sprite)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        downPoint = point
        let localHead = CGRect(x: bounds.width * 0.125, y: bounds.height * 0.45,
                               width: bounds.width * 0.75, height: bounds.height * 0.42)
        let screenHead = localHead.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        gesture = PetPointerGesture(start: point, at: event.timestamp,
                                    head: !isDocked && screenHead.contains(point) ? screenHead : nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isDocked, let window, let downPoint else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        guard let outcome = gesture?.move(to: point, at: event.timestamp) else { return }
        switch outcome {
        case .pet: onEvent?(.petted)
        case .beginDrag:
            onDragGrab?(downPoint)
            onEvent?(.dragBegan)
            onEvent?(.dragged(screenLocation: point))
        case .moveDrag: onEvent?(.dragged(screenLocation: point))
        case .tap, .endDrag: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelGesture() }
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        switch gesture?.end(at: point, time: event.timestamp) {
        case .tap?:
            onEvent?(.tapped)
            if event.clickCount >= 2 { onDoubleClick?() }
        case .endDrag?: onEvent?(.dragEnded(screenLocation: point))
        default: break
        }
    }

    func cancelGesture() {
        gesture = nil
        downPoint = nil
    }
}
