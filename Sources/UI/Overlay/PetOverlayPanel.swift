import AppKit

final class PetOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let petView: PetPointerView
    private var pack: PetPack?
    private var animationAllowed = true
    private var interactionLocked = false
    private let monitorCleanup = MonitorCleanupBox()
    private var appResignObserver: NSObjectProtocol?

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

    var onFilesDropped: (([URL]) -> Void)? {
        get { petView.onFilesDropped }
        set { petView.onFilesDropped = newValue }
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
        ignoresMouseEvents = true
        contentView = petView
        petView.localHeadHitbox = { [weak self] in self?.localHeadHitbox() }
        petView.onInteractionLockChanged = { [weak self] locked in
            self?.setInteractionLocked(locked)
        }
        petView.sprite.onFrameDisplayed = { [weak self] in
            self?.refreshMousePassthrough()
        }

        if let available = pack ?? (try? PetPackLoader.bundled()) { install(available) }
        if let bounds = NSScreen.main?.visibleFrame {
            setFrameOrigin(PetWindowGeometry.defaultOrigin(in: bounds))
        }
        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelGesture()
            }
        }
        monitorCleanup.appResignObserver = appResignObserver
    }

    deinit {
        monitorCleanup.stop()
    }

    func install(_ pack: PetPack) {
        self.pack = pack
        petView.sprite.install(pack)
        refreshMousePassthrough()
    }

    func play(_ action: PetAction, facingRight: Bool = false, reaction: PetStandardAction? = nil,
              stateName: String? = nil, immediate: Bool = false,
              playback: PetClipPlaybackOptions? = nil) {
        petView.sprite.play(action, facingRight: facingRight, reaction: reaction, stateName: stateName,
                            immediate: immediate, playback: playback)
        refreshMousePassthrough()
    }

    var onClipFinished: ((String?) -> Void)? {
        get { petView.sprite.onClipFinished }
        set { petView.sprite.onClipFinished = newValue }
    }

    func restartPlayback(immediate: Bool = false) {
        petView.sprite.restartPlayback(immediate: immediate)
        refreshMousePassthrough()
    }

    func finishLooping() {
        petView.sprite.finishLooping()
    }

    var isAdvancingGait: Bool { petView.sprite.isAdvancingGait }

    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(point)
        refreshMousePassthrough()
    }

    func setDesktopFrame(_ frame: CGRect) {
        animationAllowed = true
        if self.frame != frame { setFrame(frame, display: true) }
        petView.layoutSubtreeIfNeeded()
        keepAnimating()
        refreshMousePassthrough()
    }

    /// Keep the sprite clock running without raising this panel over the chat HUD.
    func keepAnimating() {
        animationAllowed = true
        petView.sprite.setPlaying(isVisible && animationAllowed)
    }

    var isSpritePlayingForTests: Bool { petView.sprite.playbackRunningForTests }
    var playingStateNameForTests: String? { petView.sprite.playingStateNameForTests }
    var isInteractionLockedForTests: Bool { interactionLocked }
    var spriteLayerFrameForTests: CGRect { petView.sprite.spriteLayerFrameForTests }
    func setPlayingForTests(_ playing: Bool) { petView.sprite.setPlaying(playing) }
    func setInteractionLockedForTests(_ locked: Bool) { setInteractionLocked(locked) }
    func beginHoldForTests() { petView.beginHoldForTests() }
    func pollHoldForTests(pressedButtons: Int) { petView.pollHoldForTests(pressedButtons: pressedButtons) }
    func notifyApplicationWillResignActiveForTests() { cancelGesture() }

    func setReduceMotion(_ reduce: Bool) { petView.sprite.setReduceMotion(reduce) }

    var spriteHeadHeight: CGFloat {
        guard let pack else { return frame.height }
        return PetWindowGeometry.spriteHeadHeight(
            frameWidth: pack.frameWidth, frameHeight: pack.frameHeight, anchorY: pack.anchor.y
        )
    }

    func cancelGesture() {
        petView.cancelGesture()
        setInteractionLocked(false)
    }

    /// 根据指定屏幕坐标动态切换 `ignoresMouseEvents`：空白像素穿透到底层应用，角色本体正常接收点击与拖拽。
    func updateMousePassthrough(at screenPoint: NSPoint) {
        if interactionLocked {
            if ignoresMouseEvents { ignoresMouseEvents = false }
            return
        }
        guard frame.contains(screenPoint) else {
            if !ignoresMouseEvents { ignoresMouseEvents = true }
            return
        }
        petView.layoutSubtreeIfNeeded()
        let windowPoint = convertPoint(fromScreen: screenPoint)
        let inPet = petView.convert(windowPoint, from: nil)
        let inSprite = petView.sprite.convert(inPet, from: petView)
        let shouldIgnore = !petView.sprite.isOpaquePixel(at: inSprite)
        if ignoresMouseEvents != shouldIgnore {
            ignoresMouseEvents = shouldIgnore
        }
    }

    private func refreshMousePassthrough() {
        guard isVisible || interactionLocked else { return }
        updateMousePassthrough(at: NSEvent.mouseLocation)
    }

    private func setInteractionLocked(_ locked: Bool) {
        guard interactionLocked != locked else { return }
        interactionLocked = locked
        if locked {
            if ignoresMouseEvents { ignoresMouseEvents = false }
        } else {
            refreshMousePassthrough()
        }
    }

    private func startPassthroughTracking() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        if monitorCleanup.globalMouseMonitor == nil {
            monitorCleanup.globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshMousePassthrough()
                }
            }
        }
        if monitorCleanup.localMouseMonitor == nil {
            monitorCleanup.localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                self?.refreshMousePassthrough()
                return event
            }
        }
        if monitorCleanup.passthroughHeartbeat == nil {
            let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshMousePassthrough()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            monitorCleanup.passthroughHeartbeat = timer
        }
    }

    private func stopPassthroughTracking() {
        monitorCleanup.stopMonitors()
    }

    private func localHeadHitbox() -> CGRect? {
        guard let pack else { return nil }
        return PetWindowGeometry.spriteHeadHitbox(
            in: petView.bounds, frameWidth: pack.frameWidth, frameHeight: pack.frameHeight,
            anchorY: pack.anchor.y
        )
    }

    override func resignKey() {
        super.resignKey()
        cancelGesture()
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        petView.sprite.setPlaying(animationAllowed)
        startPassthroughTracking()
        refreshMousePassthrough()
    }

    override func orderOut(_ sender: Any?) {
        stopPassthroughTracking()
        petView.sprite.setPlaying(false)
        cancelGesture()
        ignoresMouseEvents = true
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

private final class MonitorCleanupBox: @unchecked Sendable {
    var globalMouseMonitor: Any?
    var localMouseMonitor: Any?
    var passthroughHeartbeat: Timer?
    var appResignObserver: NSObjectProtocol?

    func stopMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        passthroughHeartbeat?.invalidate()
        passthroughHeartbeat = nil
    }

    func stop() {
        stopMonitors()
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
            self.appResignObserver = nil
        }
    }

    deinit { stop() }
}

private final class GestureCleanupBox: @unchecked Sendable {
    var holdTimer: Timer?

    deinit {
        holdTimer?.invalidate()
    }
}

private final class PetPointerView: NSView {
    let sprite: PixelSpriteLayerView
    var onEvent: ((PetStateEvent) -> Void)?
    var onDragGrab: ((CGPoint) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onFilesDropped: (([URL]) -> Void)?
    var localHeadHitbox: (() -> CGRect?)?
    var onInteractionLockChanged: ((Bool) -> Void)?

    private var gesture: PetPointerGesture?
    private var downPoint: CGPoint?
    private let gestureCleanup = GestureCleanupBox()

    override init(frame frameRect: NSRect) {
        sprite = PixelSpriteLayerView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        sprite.autoresizingMask = [.width, .height]
        addSubview(sprite)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        gestureCleanup.holdTimer?.invalidate()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onFilesDropped != nil, !droppedFileURLs(from: sender).isEmpty else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let handler = onFilesDropped else { return false }
        let urls = droppedFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        handler(urls)
        return true
    }

    private func droppedFileURLs(from info: NSDraggingInfo) -> [URL] {
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
        ])
        return (objects as? [URL]) ?? []
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        let local = convert(point, from: superview)
        let inSprite = sprite.convert(local, from: self)
        return sprite.isOpaquePixel(at: inSprite) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        onInteractionLockChanged?(true)
        let point = window.convertPoint(toScreen: event.locationInWindow)
        downPoint = point
        let screenHead = screenHead(in: window)
        gesture = PetPointerGesture(start: point, at: event.timestamp,
                                    head: screenHead?.contains(point) == true ? screenHead : nil)
        gestureCleanup.holdTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollHold()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        gestureCleanup.holdTimer = timer
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let downPoint else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        apply(gesture?.move(to: point, at: event.timestamp), point: point, grab: downPoint)
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelGesture() }
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        switch gesture?.end(at: point, time: event.timestamp) {
        case .pet?: onEvent?(.petted)
        case .tap?:
            onEvent?(.tapped)
            if event.clickCount >= 2 { onDoubleClick?() }
        case .endDrag?: onEvent?(.dragEnded(screenLocation: point))
        default: break
        }
    }

    func cancelGesture() {
        gestureCleanup.holdTimer?.invalidate()
        gestureCleanup.holdTimer = nil
        gesture = nil
        downPoint = nil
        onInteractionLockChanged?(false)
    }

    func beginHoldForTests() {
        onInteractionLockChanged?(true)
        downPoint = CGPoint(x: 1, y: 1)
        gesture = PetPointerGesture(start: CGPoint(x: 1, y: 1), at: 0, head: nil)
    }

    func pollHoldForTests(pressedButtons: Int) {
        pollHold(pressedButtons: pressedButtons)
    }

    private func pollHold() {
        pollHold(pressedButtons: NSEvent.pressedMouseButtons)
    }

    private func pollHold(pressedButtons: Int) {
        if pressedButtons & (1 << 0) == 0 {
            cancelGesture()
            return
        }
        guard let downPoint else { return }
        apply(gesture?.poll(at: NSEvent.mouseLocation, time: ProcessInfo.processInfo.systemUptime),
              point: NSEvent.mouseLocation, grab: downPoint)
    }

    private func apply(_ outcome: PetPointerGesture.Outcome?, point: CGPoint, grab: CGPoint) {
        switch outcome {
        case .pet?: onEvent?(.petted)
        case .beginDrag?:
            onDragGrab?(grab)
            onEvent?(.dragBegan)
            onEvent?(.dragged(screenLocation: point))
        case .moveDrag?: onEvent?(.dragged(screenLocation: point))
        default: break
        }
    }

    private func screenHead(in window: NSWindow) -> CGRect? {
        guard let local = localHeadHitbox?() else { return nil }
        return local.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
    }
}
