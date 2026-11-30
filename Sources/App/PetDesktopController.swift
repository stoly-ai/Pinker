import AppKit
import Observation
import ServiceManagement

enum PetDesktopPreferences {
    static let incognitoKey = "PixelPet.incognito"
    static let skinPathKey = "PixelPet.skinPath"
    static let positionKey = "PixelPet.desktopPosition"
    static let summonKey = "PixelPet.desktopSummon"

    static func isIncognito(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: incognitoKey)
    }

    static func isDesktopSummonEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: summonKey) == nil { return true }
        return defaults.bool(forKey: summonKey)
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
    @ObservationIgnored private var travelGeneration = 0
    @ObservationIgnored private var summonWaveCount = 0
    @ObservationIgnored private var renderedState: PetState?
    @ObservationIgnored private var desktopOrigin: CGPoint?
    @ObservationIgnored private var dragOffset: CGPoint?
    @ObservationIgnored private var finishInterruptedDrag = false
    @ObservationIgnored private var contextSignal: PetContextSignal?
    @ObservationIgnored private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    @ObservationIgnored private var started = false
    private(set) var windowSize = PetWindowGeometry.desktopSize
    @ObservationIgnored private var currentPack: PetPack?
    @ObservationIgnored private var packDirectory: URL?
    @ObservationIgnored private var heldPose: (name: String, until: Date)?
    @ObservationIgnored private var poseDirector = PetPoseDirector()
    @ObservationIgnored private var lastIdleSeconds: TimeInterval = 0
    @ObservationIgnored private var lastActivity: CompanionActivity = .none
    @ObservationIgnored private var panicUntil: Date?
    @ObservationIgnored private var summonTarget: CGPoint?
    @ObservationIgnored private var summonBounds: CGRect?
    @ObservationIgnored private var musicTask: Task<Void, Never>?
    @ObservationIgnored private var music = MusicRotation()
    @ObservationIgnored private var musicClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var summonMonitor: DesktopSummonMonitor?
    @ObservationIgnored private var tapTimes: [TimeInterval] = []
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
    private(set) var desktopSummonEnabled: Bool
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
        desktopSummonEnabled = PetDesktopPreferences.isDesktopSummonEnabled(in: defaults)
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
            install(builtIn, isBuiltIn: true)
        }

        if let position = defaults.dictionary(forKey: PetDesktopPreferences.positionKey),
           let x = position["x"] as? Double, let y = position["y"] as? Double,
           x.isFinite, y.isFinite {
            desktopOrigin = CGPoint(x: x, y: y)
        }
        rehome()
        overlay?.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
        reconcileSummonMonitor()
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
        reconcileSummonMonitor()
    }

    func setIncognito(_ value: Bool) {
        incognito = value
        defaults.set(value, forKey: PetDesktopPreferences.incognitoKey)
    }

    func setDesktopSummonEnabled(_ value: Bool) {
        desktopSummonEnabled = value
        defaults.set(value, forKey: PetDesktopPreferences.summonKey)
        reconcileSummonMonitor()
    }

    var isSummonListening: Bool { summonMonitor?.isListening == true }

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
        if case .tapped = event, registerRapidPoke() {
            panicUntil = Date().addingTimeInterval(3)
            synchronize(force: true)
            return
        }
        let wasDragging = arbiter.state == .dragging
        let displayRevision = arbiter.displayRevision
        let videoWasActive = stableContextSignal == .watchingVideo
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
            cancelTravel(includingSummon: true)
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
        let walkAvailabilityChanged = videoWasActive != (stableContextSignal == .watchingVideo)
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

    private var stableContextSignal: PetContextSignal? {
        if case .context(let signal) = arbiter.state { return signal }
        return nil
    }

    func companionSampleFlags() -> (hidden: Bool, paused: Bool, activity: CompanionActivity) {
        let app = NSWorkspace.shared.frontmostApplication
        let activity = Self.activity(signal: stableContextSignal, bundleID: app?.bundleIdentifier, bundleURL: app?.bundleURL)
        return (focusHidden, arbiter.state == .hidden, activity)
    }

    func noteAmbient(idleSeconds: TimeInterval, activity: CompanionActivity) {
        lastIdleSeconds = idleSeconds
        lastActivity = activity
        let listening = activity == .music || stableContextSignal == .listeningToMusic
        switch music.setListening(listening, now: musicClock()) {
        case .entered:
            poseDirector.resetMusic()
            startMusicLoop()
        case .exited:
            poseDirector.resetMusic()
            musicTask?.cancel()
            musicTask = nil
        case .unchanged:
            if music.isListening { startMusicLoop() }
        }
        if started, arbiter.state.priority >= .context { synchronize(force: true) }
    }

    var isSummoning: Bool { summonTarget != nil }
    var heldPoseNameForTests: String? { heldPose?.name }
    var summonWaveCountForTests: Int { summonWaveCount }

    func noteFailure() {
        panicUntil = Date().addingTimeInterval(3)
        if started { synchronize(force: true) }
    }

    func summon(to point: CGPoint) {
        guard started, !focusHidden, arbiter.state.priority >= .context,
              let screen = screen(containing: point) else { return }
        let bounds = screen.visibleFrame
        let target = PetWindowGeometry.origin(
            CGPoint(x: point.x - windowSize.width / 2, y: point.y - 12),
            for: windowSize, in: bounds
        )
        cancelTravel(includingSummon: false)
        summonTarget = target
        summonBounds = bounds
        panicUntil = nil
        heldPose = nil
        summonWaveCount = 0
        let originX = desktopOrigin?.x ?? overlay?.frame.minX ?? target.x
        startTravel(right: target.x >= originX, running: true, target: target)
        synchronize(force: true)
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

    private static func activity(signal: PetContextSignal?, bundleID: String?, bundleURL: URL? = nil) -> CompanionActivity {
        let rules = AppContextRules()
        if rules.isGame(bundleID: bundleID, category: AppContextRules.category(from: bundleURL)) {
            return .gaming
        }
        switch signal {
        case .working: return .working
        case .watchingVideo: return .video
        case .listeningToMusic: return .music
        case nil:
            if let bundleID, rules.browsers.contains(bundleID.lowercased()) { return .browsing }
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
                reconcileSummonMonitor()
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
        let summoning = summonTarget != nil && state != .hidden && state != .dragging
        if !summoning {
            cancelTravel(includingSummon: summonTarget != nil)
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
        if state == .reaction(.returned), let edge = previous?.edge {
            desktopOrigin = PetWindowGeometry.returnOrigin(from: overlay.frame, edge: edge, in: bounds,
                                                           window: windowSize)
            persistPosition()
        }
        if !summoning {
            let desktop = PetWindowGeometry.origin(desktopOrigin ?? origin, for: windowSize, in: bounds)
            desktopOrigin = desktop
            overlay.setPlacement(.desktop, frame: CGRect(origin: desktop, size: windowSize))
            pullBackIfOffscreen(in: bounds)
        }

        if let panicUntil, panicUntil > Date() {
            switch state {
            case .hidden, .dragging: break
            default:
                play(PetPose.semantic("failed", immediate: true))
                if !overlay.isVisible { overlay.orderFrontRegardless() }
                return
            }
        }
        if let held = heldPose, held.until > Date(), Self.acceptsPose(state) {
            play(PetPose.semantic(held.name))
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        if let target = summonTarget, summoning {
            let originX = desktopOrigin?.x ?? overlay.frame.minX
            play(PetPose.semantic(target.x >= originX ? "run_right" : "run_left"))
            if walkTask == nil {
                startTravel(right: target.x >= originX, running: true, target: target)
            }
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        if case .reaction(let response) = state, let line = lineForReaction?(response) {
            let pose = response == .happy ? DialogueScene.petting.pose : DialogueScene.click.pose
            heldPose = (resolvedPose(pose), Date().addingTimeInterval(6))
            play(PetPose.semantic(heldPose?.name ?? pose))
            let panel = companionBubble ?? CompanionBubblePanel()
            companionBubble = panel
            panel.onActivate = { [weak self] text in self?.onCompanionLine?(text) }
            panel.present(line, above: overlay.frame, in: bounds, seconds: 6)
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        let pose = poseDirector.pose(state: state, idleSeconds: lastIdleSeconds, activity: lastActivity, now: Date())
        play(pose)
        switch state {
        case .idle(.walking(let right)) where stableContextSignal != .watchingVideo:
            startTravel(right: right, running: false)
        case .idle(.running(let right)) where stableContextSignal != .watchingVideo:
            startTravel(right: right, running: true)
        default: break
        }
        if case .reaction(let response) = state, let bubble = response.bubble {
            let panel = reaction ?? PetReactionPanel()
            self.reaction = panel
            panel.present(bubble, above: overlay.frame, in: bounds)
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
            persistPosition()
        }
    }

    func setReduceMotionForTests(_ reduce: Bool) { setReduceMotion(reduce) }

    func beginIdleTravelForTests(right: Bool, running: Bool) {
        startTravel(right: right, running: running)
    }

    private func startTravel(right: Bool, running: Bool, target: CGPoint? = nil) {
        travelGeneration += 1
        let token = travelGeneration
        walkTask?.cancel()
        walkTask = nil
        guard !reduceMotion else {
            if let target {
                desktopOrigin = target
                overlay?.setFrameOrigin(target)
                finishSummon(arrivedAt: target, generation: token)
            }
            return
        }
        walkTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.travelGeneration == token {
                    self.walkTask = nil
                }
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) }
                catch { return }
                guard let self, self.travelGeneration == token, !Task.isCancelled else { return }
                guard self.advanceTravel(right: right, running: running, target: target, generation: token)
                else { return }
            }
        }
    }

    private func advanceTravel(right: Bool, running: Bool, target: CGPoint?, generation: Int) -> Bool {
        guard travelGeneration == generation,
              let origin = desktopOrigin, let bounds = screenForDesktop()?.visibleFrame,
              let overlay else { return false }
        if let target {
            guard summonTarget == target else { return false }
            let dx = target.x - origin.x
            let dy = target.y - origin.y
            if hypot(dx, dy) <= 8 {
                let dest = PetWindowGeometry.origin(target, for: windowSize, in: summonBounds ?? bounds)
                desktopOrigin = dest
                overlay.setFrameOrigin(dest)
                persistPosition()
                finishSummon(arrivedAt: target, generation: generation)
                return false
            }
            let step: CGFloat = 8
            let distance = max(hypot(dx, dy), 1)
            let proposed = CGPoint(x: origin.x + dx / distance * step, y: origin.y + dy / distance * step)
            desktopOrigin = proposed
            overlay.setFrameOrigin(proposed)
            return proposed != origin
        }
        let proposed = CGPoint(x: origin.x + (right ? (running ? 8 : 2) : (running ? -8 : -2)), y: origin.y)
        let next = PetWindowGeometry.origin(proposed, for: windowSize, in: bounds)
        guard origin != next else { return false }
        desktopOrigin = next
        overlay.setFrameOrigin(next)
        return true
    }

    private func finishSummon(arrivedAt target: CGPoint, generation: Int) {
        guard travelGeneration == generation, summonTarget == target else { return }
        summonTarget = nil
        summonBounds = nil
        walkTask = nil
        summonWaveCount += 1
        heldPose = (resolvedPose("waving"), Date().addingTimeInterval(3))
        persistPosition()
        synchronize(force: true)
    }

    private func cancelTravel(includingSummon: Bool) {
        travelGeneration += 1
        walkTask?.cancel()
        walkTask = nil
        if includingSummon {
            summonTarget = nil
            summonBounds = nil
        }
    }

    private func play(_ pose: PetPose) {
        overlay?.play(pose.action, facingRight: pose.facingRight, reaction: pose.reaction,
                      stateName: pose.stateName, immediate: pose.immediate)
    }

    private func reconcileSummonMonitor() {
        let shouldListen = started && desktopSummonEnabled && !focusHidden && arbiter.state != .hidden
        if shouldListen {
            if summonMonitor?.isListening != true { startSummonMonitor() }
        } else {
            summonMonitor?.stop()
        }
    }

    private func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) })
            ?? NSScreen.screens.first(where: { $0.visibleFrame.contains(point) })
    }

    private func pullBackIfOffscreen(in bounds: CGRect) {
        guard summonTarget == nil, let origin = desktopOrigin else { return }
        let safe = PetWindowGeometry.origin(origin, for: windowSize, in: bounds)
        let frame = CGRect(origin: origin, size: windowSize)
        guard !bounds.insetBy(dx: -1, dy: -1).intersects(frame.insetBy(dx: 8, dy: 8)), origin != safe else { return }
        summonTarget = safe
    }

    private func startSummonMonitor() {
        summonMonitor?.stop()
        let monitor = DesktopSummonMonitor(
            enabled: { [weak self] in self?.desktopSummonEnabled == true },
            petVisible: { [weak self] in
                guard let self else { return false }
                return !self.focusHidden && self.arbiter.state != .hidden
            },
            onSummon: { [weak self] point in self?.summon(to: point) }
        )
        summonMonitor = monitor
        monitor.start()
    }

    private func startMusicLoop() {
        guard musicTask == nil, started else { return }
        musicTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let wait: TimeInterval
                if let self {
                    let now = self.musicClock()
                    wait = max(0.001, (self.music.deadline ?? now + self.music.interval) - now)
                } else {
                    return
                }
                do { try await Task.sleep(for: .seconds(wait)) }
                catch { return }
                guard let self, self.music.isListening else { return }
                if self.music.advance(now: self.musicClock()) {
                    _ = self.poseDirector.tickMusic()
                    self.synchronize(force: true)
                }
            }
            self?.musicTask = nil
        }
    }

    private func registerRapidPoke() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        tapTimes.append(now)
        tapTimes.removeAll { now - $0 > 2 }
        guard tapTimes.count >= 5 else { return false }
        tapTimes.removeAll()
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
        musicTask?.cancel()
        summonMonitor?.stop()
    }
}
