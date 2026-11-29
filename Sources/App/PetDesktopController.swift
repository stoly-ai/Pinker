import AppKit
import Observation
import ServiceManagement

enum PetDesktopPreferences {
    static let incognitoKey = "PixelPet.incognito"
    static let skinPathKey = "PixelPet.skinPath"
    static let positionKey = "PixelPet.desktopPosition"

    static func isIncognito(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: incognitoKey)
    }
}

@MainActor
@Observable
final class PetDesktopController {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let login: LoginItemControl
    @ObservationIgnored private var arbiter = PetStateArbiter()
    @ObservationIgnored private lazy var monitor = ContextMonitor { [weak self] signal in
        self?.send(.contextChanged(signal))
    }
    @ObservationIgnored private lazy var lifecycle = SystemLifecycleObserver(
        events: { [weak self] in self?.send($0) },
        motionChanged: { [weak self] in self?.setReduceMotion($0) }
    )
    @ObservationIgnored private var overlay: PetOverlayPanel?
    @ObservationIgnored private var reaction: PetReactionPanel?
    @ObservationIgnored private var builtIn: PetPack?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var walkTask: Task<Void, Never>?
    @ObservationIgnored private var renderedState: PetState?
    @ObservationIgnored private var desktopOrigin: CGPoint?
    @ObservationIgnored private var dragOffset: CGPoint?
    @ObservationIgnored private var finishInterruptedDrag = false
    @ObservationIgnored private var contextSignal: PetContextSignal?
    @ObservationIgnored private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    @ObservationIgnored private var started = false
    @ObservationIgnored private var windowSize = PetWindowGeometry.desktopSize
    @ObservationIgnored private var currentPack: PetPack?
    @ObservationIgnored private var packDirectory: URL?
    @ObservationIgnored private var heldPose: (name: String, until: Date)?
    @ObservationIgnored private var companionBubble: CompanionBubblePanel?
    @ObservationIgnored var lineForReaction: ((PetReaction) -> String?)?
    @ObservationIgnored var onCompanionLine: ((String) -> Void)?
    @ObservationIgnored var onPause: ((Bool) -> Void)?
    @ObservationIgnored var onFocusHidden: ((Bool) -> Void)?
    @ObservationIgnored var onDoubleClick: (() -> Void)? {
        didSet { overlay?.onDoubleClick = { [weak self] in self?.onDoubleClick?() } }
    }
    var overlayPanel: PetOverlayPanel? { overlay }

    private(set) var focusHidden = false
    private(set) var incognito: Bool
    private(set) var petName = "后藤一里"
    private(set) var isUsingBuiltIn = true
    private(set) var packMessage: String?
    private(set) var loginStatus = SMAppService.Status.notRegistered
    private(set) var loginMessage: String?

    var loginEnabled: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    init(defaults: UserDefaults = .standard, login: LoginItemControl = .init()) {
        self.defaults = defaults
        self.login = login
        incognito = PetDesktopPreferences.isIncognito(in: defaults)
    }

    func prepareLifecycle() { lifecycle.start() }

    func start() {
        guard !started else { return }
        started = true
        refreshLogin()
        do {
            builtIn = try PetPackLoader.bundled()
        } catch {
            packMessage = error.localizedDescription
        }
        overlay = PetOverlayPanel(pack: builtIn)
        overlay?.onDragGrab = { [weak self] point in self?.grab(point) }
        overlay?.onEvent = { [weak self] in self?.send($0) }
        if let path = defaults.string(forKey: PetDesktopPreferences.skinPathKey) {
            loadPack(from: URL(fileURLWithPath: path, isDirectory: true))
        } else if let builtIn {
            currentPack = builtIn
            packDirectory = PetPackLoader.bundledDirectory()
            petName = builtIn.name
        }

        if let position = defaults.dictionary(forKey: PetDesktopPreferences.positionKey),
           let x = position["x"] as? Double, let y = position["y"] as? Double,
           x.isFinite, y.isFinite {
            desktopOrigin = CGPoint(x: x, y: y)
        }
        rehome()
        overlay?.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
        synchronize(force: true)
    }

    func suppressMonitorAudio(_ suppressed: Bool) {
        monitor.suppressAudio(suppressed)
    }

    func setFocusHidden(_ hidden: Bool) {
        guard hidden != focusHidden else { return }
        focusHidden = hidden
        send(.systemPauseChanged(reason: .focusHidden, isPaused: hidden))
        onFocusHidden?(hidden)
    }

    func setIncognito(_ value: Bool) {
        incognito = value
        defaults.set(value, forKey: PetDesktopPreferences.incognitoKey)
    }

    func refreshLogin() {
        loginStatus = login.status()
        if loginStatus == .requiresApproval { loginMessage = "请在系统设置的「登录项」批准 PixelPet。" }
        else { loginMessage = nil }
    }

    func setLoginEnabled(_ value: Bool) {
        do {
            try login.setEnabled(value)
            refreshLogin()
        } catch {
            loginStatus = login.status()
            loginMessage = "无法更新开机自启：\(error.localizedDescription)"
        }
    }

    func choosePack() {
        let picker = NSOpenPanel()
        picker.message = "选择包含宠物包声明和精灵图的文件夹"
        picker.prompt = "导入宠物包"
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        NSApp.activate()
        picker.begin { [weak self] result in
            guard result == .OK, let self, let url = picker.url else { return }
            self.loadPack(from: url)
            if let message = self.packMessage {
                let alert = NSAlert()
                alert.messageText = "无法导入宠物包"
                alert.informativeText = message
                alert.runModal()
            }
        }
    }

    func loadPack(from directory: URL) {
        do {
            let pack = try PetPackLoader.load(directory: directory)
            packDirectory = directory
            install(pack, isBuiltIn: false)
            defaults.set(directory.path, forKey: PetDesktopPreferences.skinPathKey)
            packMessage = nil
        } catch {
            useBuiltIn()
            packMessage = "\(error.localizedDescription)\(builtIn == nil ? "" : "已切回默认角色。")"
        }
    }

    func useBuiltIn() {
        if builtIn == nil { builtIn = try? PetPackLoader.bundled() }
        guard let builtIn else { return }
        defaults.removeObject(forKey: PetDesktopPreferences.skinPathKey)
        install(builtIn, isBuiltIn: true)
        packMessage = nil
    }

    func restorePosition() {
        send(.returnToDesktop)
        guard let bounds = mainScreen?.visibleFrame else { return }
        desktopOrigin = PetWindowGeometry.defaultOrigin(in: bounds, window: windowSize)
        persistPosition()
        synchronize(force: true)
    }

    func send(_ event: PetStateEvent) {
        let wasDragging = arbiter.state == .dragging
        let displayRevision = arbiter.displayRevision
        let videoWasActive = contextSignal == .watchingVideo
        if case .contextChanged(let signal) = event { contextSignal = signal }
        arbiter.handle(event)
        guard started else { return }
        switch event {
        case .dragged(let pointer) where arbiter.state == .dragging:
            moveDrag(to: pointer, ending: false)
        case .dragEnded(let pointer) where wasDragging:
            moveDrag(to: pointer, ending: true)
        case .displaysChanged:
            if wasDragging {
                overlay?.cancelGesture()
                arbiter.handle(.dragEnded(screenLocation: arbiter.dragLocation ?? .zero))
                dragOffset = nil
            }
            rehome()
            persistPosition()
        default: break
        }

        if wasDragging, arbiter.state.priority < .physicalInteraction {
            finishInterruptedDrag = true
            dragOffset = nil
            overlay?.cancelGesture()
            persistPosition()
        }
        if finishInterruptedDrag, arbiter.state == .dragging {
            finishInterruptedDrag = false
            arbiter.handle(.dragEnded(screenLocation: arbiter.dragLocation ?? .zero))
        }
        let walkAvailabilityChanged = videoWasActive != (contextSignal == .watchingVideo)
        synchronize(force: displayRevision != arbiter.displayRevision || walkAvailabilityChanged)
    }

    private func install(_ pack: PetPack, isBuiltIn: Bool) {
        petName = pack.name
        isUsingBuiltIn = isBuiltIn
        windowSize = PetWindowGeometry.windowSize(frameWidth: pack.frameWidth, frameHeight: pack.frameHeight,
                                                  anchorY: pack.anchor.y)
        if let bounds = screenForDesktop()?.visibleFrame, let origin = desktopOrigin {
            desktopOrigin = PetWindowGeometry.origin(origin, for: windowSize, in: bounds)
        }
        currentPack = pack
        packDirectory = isBuiltIn ? PetPackLoader.bundledDirectory() : packDirectory
        overlay?.install(pack)
        synchronize(force: true)
    }

    func noteImportedDirectory(_ directory: URL) { packDirectory = directory }

    var activePackDirectory: URL? { packDirectory }

    func companionSampleFlags() -> (hidden: Bool, paused: Bool, activity: CompanionActivity) {
        let activity = Self.activity(signal: contextSignal, bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        return (focusHidden, arbiter.state == .hidden, activity)
    }

    func showCompanion(line: String, pose: String, seconds: TimeInterval = 6) {
        let resolved = resolvedPose(pose)
        heldPose = (resolved, Date().addingTimeInterval(seconds))
        guard let overlay, let bounds = screenForDesktop()?.visibleFrame else { return }
        let panel = companionBubble ?? CompanionBubblePanel()
        companionBubble = panel
        panel.onActivate = { [weak self] text in self?.onCompanionLine?(text) }
        panel.present(line, above: overlay.frame, in: bounds, seconds: seconds)
        if let state = renderedState, Self.acceptsPose(state) {
            render(state, after: state)
        }
    }

    func dismissCompanion() { companionBubble?.orderOut(nil) }

    private func resolvedPose(_ name: String) -> String {
        if currentPack?.stateClips[name] != nil { return name }
        let fallback = name == "play_phone" || name == "failed" || name == "eat" ? "waiting" : name
        if currentPack?.stateClips[fallback] != nil { return fallback }
        return name
    }

    private static func acceptsPose(_ state: PetState) -> Bool {
        switch state {
        case .idle, .context: true
        default: false
        }
    }

    private static func activity(signal: PetContextSignal?, bundleID: String?) -> CompanionActivity {
        switch signal {
        case .working: return .working
        case .watchingVideo: return .video
        case .listeningToMusic: return .music
        case nil:
            if let bundleID, AppContextRules().browsers.contains(bundleID) { return .browsing }
            return .none
        }
    }

    private func synchronize(force: Bool = false) {
        guard started else { return }
        let next = arbiter.state
        let previous = renderedState
        if next != previous || force {
            renderedState = next
            render(next, after: previous)
            monitor.suppressAudio(next == .ai(.speaking))
            if (next == .hidden) != (previous == .hidden) || previous == nil {
                onPause?(next == .hidden)
                if next == .hidden { monitor.stop() }
                else { monitor.start() }
            }
        }
        scheduleUpdate()
    }

    private func scheduleUpdate() {
        wakeTask?.cancel()
        wakeTask = nil
        guard let delay = arbiter.secondsUntilUpdate, delay.isFinite else { return }
        wakeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.001, delay))) }
            catch { return }
            guard let self else { return }
            self.arbiter.update()
            self.synchronize()
        }
    }

    private func render(_ state: PetState, after previous: PetState?) {
        if walkTask != nil {
            walkTask?.cancel()
            walkTask = nil
            persistPosition()
        }
        guard let overlay else { return }
        if reaction?.isVisible == true { reaction?.orderOut(nil) }
        guard state != .hidden else {
            companionBubble?.orderOut(nil)
            if overlay.isVisible { overlay.orderOut(nil) }
            return
        }
        guard let screen = screenForDesktop() else { return }
        let bounds = screen.visibleFrame
        let origin = desktopOrigin ?? PetWindowGeometry.defaultOrigin(in: bounds, window: windowSize)
        if let edge = state.edge {
            let peeking = state == .sidePeek(edge)
            let dock = PetWindowGeometry.dock(edge, peeking: peeking, y: origin.y, in: bounds, window: windowSize)
            overlay.setPlacement(.edge(edge, peeking: peeking), frame: dock)
        } else {
            if state == .reaction(.returned), let edge = previous?.edge {
                desktopOrigin = PetWindowGeometry.returnOrigin(from: overlay.frame, edge: edge, in: bounds,
                                                               window: windowSize)
                persistPosition()
            }
            let desktop = PetWindowGeometry.origin(desktopOrigin ?? origin, for: windowSize, in: bounds)
            desktopOrigin = desktop
            overlay.setPlacement(.desktop, frame: CGRect(origin: desktop, size: windowSize))
        }

        if let held = heldPose, held.until > Date(), Self.acceptsPose(state) {
            overlay.play(.idle, stateName: held.name)
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        switch state {
        case .idle(.breathing): overlay.play(.idle)
        case .idle(.daydreaming): overlay.play(.media, reaction: .waiting)
        case .idle(.walking(let right)):
            if contextSignal == .watchingVideo {
                overlay.play(.idle)
            } else {
                overlay.play(.walk, facingRight: right)
                startWalking(right: right)
            }
        case .context(.working): overlay.play(.work)
        case .context(.watchingVideo), .context(.listeningToMusic): overlay.play(.media)
        case .ai(let phase):
            switch phase {
            case .listening: overlay.play(.talk, reaction: .waiting)
            case .thinking: overlay.play(.work, reaction: .review)
            case .speaking: overlay.play(.talk)
            case .runningTool: overlay.play(.work)
            }
        case .dragging: overlay.play(.drag, immediate: true)
        case .sideHide(let edge), .sidePeek(let edge):
            overlay.play(.sidePeek, facingRight: edge == .left, immediate: true)
        case .reaction(let response):
            if let line = lineForReaction?(response) {
                let pose = response == .happy ? DialogueScene.petting.pose : DialogueScene.click.pose
                heldPose = (resolvedPose(pose), Date().addingTimeInterval(6))
                overlay.play(.idle, stateName: heldPose?.name)
                let panel = companionBubble ?? CompanionBubblePanel()
                companionBubble = panel
                panel.onActivate = { [weak self] text in self?.onCompanionLine?(text) }
                panel.present(line, above: overlay.frame, in: bounds, seconds: 6)
            } else {
            switch response {
            case .wave: overlay.play(.talk, reaction: .waving)
            case .surprised, .happy, .returned: overlay.play(.drag, reaction: .jumping, immediate: true)
            case .landed: overlay.play(.idle)
            }
            if let bubble = response.bubble {
                let panel = reaction ?? PetReactionPanel()
                reaction = panel
                panel.present(bubble, above: overlay.frame, in: bounds)
            }
            }
        case .hidden: break
        }
        if !overlay.isVisible { overlay.orderFrontRegardless() }
    }

    private func grab(_ point: CGPoint) {
        guard let overlay, arbiter.state.priority >= .physicalInteraction else { return }
        dragOffset = CGPoint(x: point.x - overlay.frame.minX, y: point.y - overlay.frame.minY)
    }

    private func moveDrag(to pointer: CGPoint, ending: Bool) {
        guard let offset = dragOffset, let overlay,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? screenForDesktop()
        else { return }
        let proposed = CGPoint(x: pointer.x - offset.x, y: pointer.y - offset.y)
        let bounds = screen.visibleFrame
        let origin = PetWindowGeometry.origin(proposed, for: windowSize, in: bounds)
        desktopOrigin = origin
        overlay.setFrameOrigin(origin)
        if ending {
            dragOffset = nil
            if let edge = PetWindowGeometry.edge(for: proposed, pointer: pointer, in: bounds, window: windowSize) {
                arbiter.handle(.sideHide(edge: edge))
            }
            persistPosition()
        }
    }

    private func startWalking(right: Bool) {
        guard !reduceMotion else { return }
        walkTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) }
                catch { return }
                guard let self, self.advanceWalk(right: right) else { return }
            }
        }
    }

    private func advanceWalk(right: Bool) -> Bool {
        guard let origin = desktopOrigin, let bounds = screenForDesktop()?.visibleFrame,
              let overlay else { return false }
        let proposed = CGPoint(x: origin.x + (right ? 2 : -2), y: origin.y)
        let next = PetWindowGeometry.origin(proposed, for: windowSize, in: bounds)
        guard origin != next else { return false }
        desktopOrigin = next
        overlay.setFrameOrigin(next)
        return true
    }

    private func setReduceMotion(_ reduce: Bool) {
        reduceMotion = reduce
        overlay?.setReduceMotion(reduce)
        synchronize(force: true)
    }

    private var mainScreen: NSScreen? { NSScreen.screens.first ?? NSScreen.main }

    private func screenForDesktop() -> NSScreen? {
        guard let origin = desktopOrigin else { return mainScreen }
        let size = windowSize
        let center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        return NSScreen.screens.first(where: { $0.visibleFrame.contains(center) }) ?? mainScreen
    }

    private func rehome() {
        guard let bounds = screenForDesktop()?.visibleFrame else { return }
        if let saved = desktopOrigin {
            desktopOrigin = PetWindowGeometry.origin(saved, for: windowSize, in: bounds)
        } else {
            desktopOrigin = PetWindowGeometry.defaultOrigin(in: bounds, window: windowSize)
        }
    }

    private func persistPosition() {
        guard let origin = desktopOrigin else { return }
        defaults.set(["x": Double(origin.x), "y": Double(origin.y)], forKey: PetDesktopPreferences.positionKey)
    }

    deinit {
        wakeTask?.cancel()
        walkTask?.cancel()
    }
}
