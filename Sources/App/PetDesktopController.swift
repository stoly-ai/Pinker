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

struct PosePreviewItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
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
    @ObservationIgnored private var holdingFidget = false
    @ObservationIgnored private var desktopIdleStarted: Date?
    @ObservationIgnored private var fidgetReleaseTask: Task<Void, Never>?
    @ObservationIgnored private var activityCadence = CompanionActivityCadence()
    @ObservationIgnored private var lastRenderedCadencePose: String?
    @ObservationIgnored private var exitingFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var panicUntil: Date?
    @ObservationIgnored private var musicTask: Task<Void, Never>?
    @ObservationIgnored private var music = MusicRotation()
    @ObservationIgnored private var musicClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var chatting = false
    @ObservationIgnored private var previewTravel: (right: Bool, running: Bool)?
    @ObservationIgnored private var gaitOriginX: CGFloat?
    @ObservationIgnored private var gaitBudget: CGFloat?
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
    private(set) var previewingPoseId: String?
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
        overlay?.onClipFinished = { [weak self] name in self?.clipFinished(name) }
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

    func setChatting(_ value: Bool) {
        chatting = value
        if value {
            previewingPoseId = nil
            previewTravel = nil
            cancelTravel()
            heldPose = (resolvedPose("waiting"), Date.distantFuture)
        } else if heldPose?.until == .distantFuture {
            heldPose = nil
        }
        if started { synchronize(force: true) }
        if value { overlay?.keepAnimating() }
    }

    var isChattingForTests: Bool { chatting }
    var isTravelingForTests: Bool { walkTask != nil }
    var gaitBudgetForTests: CGFloat? { gaitBudget }

    var previewablePoses: [PosePreviewItem] {
        guard let clips = currentPack?.stateClips else { return [] }
        return Self.posePreviewOrder.compactMap { id in
            guard clips[id] != nil else { return nil }
            return PosePreviewItem(id: id, title: Self.posePreviewTitles[id] ?? id)
        }
    }

    func previewPose(_ name: String) {
        guard started, !focusHidden else { return }
        chatting = false
        let travel: (right: Bool, running: Bool)?
        switch name {
        case "walk_left": travel = (false, false)
        case "run_left": travel = (false, true)
        case "run_right": travel = (true, true)
        default: travel = nil
        }
        let resolved = resolvedPose(name)
        cancelTravel()
        previewingPoseId = name
        previewTravel = travel
        heldPose = (resolved, Date().addingTimeInterval(Self.posePreviewSeconds))
        synchronize(force: true)
        overlay?.restartPlayback(immediate: name == "drag")
    }

    func stopPosePreview() {
        guard previewingPoseId != nil else { return }
        previewingPoseId = nil
        previewTravel = nil
        heldPose = nil
        cancelTravel()
        if started { synchronize(force: true) }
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
        if case .tapped = event, registerRapidPoke() {
            panicUntil = Date().addingTimeInterval(3)
            clearFidgetHold()
            synchronize(force: true)
            return
        }
        switch event {
        case .dragBegan, .tapped, .petted:
            clearFidgetHold()
        default: break
        }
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
            cancelTravel()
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
        let activityChanged = adoptActivity(currentActivity())
        synchronize(force: displayRevision != arbiter.displayRevision || walkAvailabilityChanged
                    || activityChanged)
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
        return (focusHidden, arbiter.state == .hidden, currentActivity())
    }

    func noteAmbient(idleSeconds: TimeInterval, activity: CompanionActivity) {
        lastIdleSeconds = idleSeconds
        _ = adoptActivity(activity)
        let listening = activity == .music || contextSignal == .listeningToMusic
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

    var heldPoseNameForTests: String? { heldPose?.name }
    var lastActivityForTests: CompanionActivity { lastActivity }
    var holdingFidgetForTests: Bool { holdingFidget }
    var heldPoseIsDistantForTests: Bool { heldPose?.until == .distantFuture }
    var arbiterStateForTests: PetState { arbiter.state }

    func poseNameAfterForegroundForTests(bundleID: String?, signal: PetContextSignal?,
                                         idleSeconds: TimeInterval, now: Date,
                                         idleBehavior: PetIdleBehavior = .breathing) -> String? {
        contextSignal = signal
        lastIdleSeconds = idleSeconds
        arbiter.setIdleForTests(idleBehavior)
        _ = adoptActivity(Self.activity(signal: signal, bundleID: bundleID))
        return poseDirector.pose(state: arbiter.state, idleSeconds: effectiveIdleSeconds(),
                                 activity: lastActivity, now: now).stateName
    }

    func lockFidgetForTests(name: String) {
        lastActivity = .none
        lockFiniteFidget(ifNeeded: PetPose.named(name), state: .idle(.daydreaming))
    }

    func expireFidgetHoldForTests() {
        if let held = heldPose { heldPose = (held.name, .distantPast) }
        releaseExpiredFidgetHold()
    }

    func noteFailure() {
        panicUntil = Date().addingTimeInterval(3)
        if started { synchronize(force: true) }
    }

    @discardableResult
    func showCompanion(line: String, pose: String, seconds: TimeInterval = 6) -> Bool {
        guard previewingPoseId == nil, !focusHidden else { return false }
        let resolved = resolvedPose(pose)
        heldPose = (resolved, Date().addingTimeInterval(seconds))
        guard let overlay, let bounds = screenForDesktop()?.visibleFrame else { return false }
        let panel = companionBubble ?? CompanionBubblePanel()
        companionBubble = panel
        panel.onActivate = { [weak self] text in self?.onCompanionLine?(text) }
        panel.present(line, above: overlay.frame, in: bounds, seconds: seconds,
                      headHeight: overlay.spriteHeadHeight)
        if let state = renderedState, Self.acceptsPose(state) {
            render(state, after: state)
        }
        return true
    }

    func dismissCompanion() { companionBubble?.orderOut(nil) }

    private func resolvedPose(_ name: String) -> String {
        if currentPack?.stateClips[name] != nil { return name }
        let fallback = name == "play_phone" || name == "failed" || name == "eat" ? "waiting" : name
        if currentPack?.stateClips[fallback] != nil { return fallback }
        return name
    }

    private static let posePreviewSeconds: TimeInterval = 20
    private static let posePreviewOrder = [
        "idle", "walk_left", "run_left", "run_right", "drag",
        "waving", "jumping", "waiting", "watch_tv", "play_game", "play_guitar",
        "strumming_guitar", "strumming_guitar_2", "play_phone", "eat", "review", "failed",
    ]
    private static let posePreviewTitles: [String: String] = [
        "idle": "待机",
        "walk_left": "向左走",
        "run_left": "向左跑",
        "run_right": "向右跑",
        "drag": "被提起",
        "waving": "挥手",
        "jumping": "跳跃",
        "waiting": "等待",
        "watch_tv": "看电视",
        "play_game": "玩游戏",
        "play_guitar": "弹吉他",
        "strumming_guitar": "轻弹吉他",
        "strumming_guitar_2": "轻弹吉他 2",
        "play_phone": "玩手机",
        "eat": "吃东西",
        "review": "思考",
        "failed": "失败",
    ]

    private static func acceptsPose(_ state: PetState) -> Bool {
        switch state {
        case .idle, .context: true
        default: false
        }
    }

    static func travelIntent(state: PetState, pose: PetPose, blocksTravel: Bool) -> (right: Bool, running: Bool)? {
        guard !blocksTravel, pose.stateName != "waiting" else { return nil }
        switch state {
        case .idle(.walking(let right)):
            guard pose.action == .walk, pose.stateName?.hasPrefix("run_") != true else { return nil }
            return (right, false)
        case .idle(.running(let right)):
            guard pose.stateName == (right ? "run_right" : "run_left") else { return nil }
            return (right, true)
        default:
            return nil
        }
    }

    private var blocksTravel: Bool {
        switch lastActivity {
        case .working, .video, .music, .browsing, .gaming: true
        case .none: false
        }
    }

    private func currentActivity() -> CompanionActivity {
        let snap = monitor.lastSnapshot
        return Self.activity(signal: contextSignal, bundleID: snap.bundleID, bundleURL: snap.bundleURL)
    }

    @discardableResult
    private func adoptActivity(_ activity: CompanionActivity) -> Bool {
        let changed = activity != lastActivity
        guard changed else { return false }
        exitingFallbackTask?.cancel()
        exitingFallbackTask = nil
        if activity == .none {
            activityCadence.resetAll()
        } else {
            activityCadence.adopt(contextActivity: activity)
        }
        clearFidgetHold()
        lastRenderedCadencePose = nil
        if activity == .none {
            lastIdleSeconds = 0
            desktopIdleStarted = Date()
            arbiter.resetIdleToBreathing()
            cancelTravel()
            clearFidgetHold()
        } else {
            desktopIdleStarted = nil
            if lastActivity == .none {
                clearFidgetHold()
            }
        }
        lastActivity = activity
        return true
    }

    private func clearFidgetHold() {
        fidgetReleaseTask?.cancel()
        fidgetReleaseTask = nil
        poseDirector.clearFidget()
        guard holdingFidget else { return }
        holdingFidget = false
        heldPose = nil
    }

    private static func isFiniteFidgetClip(_ name: String) -> Bool {
        name == "jumping" || PetClipPolicy.timedLoopSeconds(for: name) != nil
    }

    private func fidgetHoldUntil(for name: String) -> Date {
        if reduceMotion {
            return Date().addingTimeInterval(PetClipPolicy.timedLoopSeconds(for: name) ?? 4)
        }
        return .distantFuture
    }

    private func lockFiniteFidget(ifNeeded pose: PetPose, state: PetState) {
        guard case .idle(.daydreaming) = state, lastActivity == .none, !holdingFidget,
              let name = pose.stateName, Self.isFiniteFidgetClip(name) else { return }
        holdingFidget = true
        heldPose = (resolvedPose(name), fidgetHoldUntil(for: name))
        scheduleFidgetRelease()
    }

    private func tightenFidgetHoldForReduceMotion() {
        guard holdingFidget, let held = heldPose else { return }
        heldPose = (held.name, fidgetHoldUntil(for: held.name))
        scheduleFidgetRelease()
    }

    private func scheduleFidgetRelease() {
        fidgetReleaseTask?.cancel()
        fidgetReleaseTask = nil
        guard holdingFidget, let until = heldPose?.until, until != .distantFuture else { return }
        let delay = max(0.001, until.timeIntervalSinceNow)
        fidgetReleaseTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            self?.releaseExpiredFidgetHold()
        }
    }

    private func releaseExpiredFidgetHold() {
        guard holdingFidget, let until = heldPose?.until, until <= Date() else { return }
        clearFidgetHold()
        if started { synchronize(force: true) }
    }

    private func effectiveIdleSeconds() -> TimeInterval {
        guard let started = desktopIdleStarted else { return lastIdleSeconds }
        return min(lastIdleSeconds, Date().timeIntervalSince(started))
    }

    static func activity(signal: PetContextSignal?, bundleID: String?, bundleURL: URL? = nil) -> CompanionActivity {
        let rules = AppContextRules()
        let category = AppContextRules.category(from: bundleURL)
        if bundleID == nil || rules.isDesktopShell(bundleID) { return .none }
        if rules.isGame(bundleID: bundleID, category: category) {
            return .gaming
        }
        if rules.isSupportedBrowser(bundleID) {
            switch signal {
            case .watchingVideo: return .video
            case .listeningToMusic: return .music
            case .working: return .working
            default: return .browsing
            }
        }
        switch signal {
        case .working: return .working
        case .watchingVideo: return .video
        case .listeningToMusic: return .music
        case nil:
            switch rules.appSignal(bundleID: bundleID, category: category) {
            case .working: return .working
            case .watchingVideo: return .video
            case .listeningToMusic: return .music
            case nil: return .none
            }
        }
    }

    private func synchronize(force: Bool = false) {
        guard started else { return }
        let activityChanged = adoptActivity(currentActivity())
        let now = Date()
        activityCadence.adopt(contextActivity: lastActivity)
        if let transition = activityCadence.tick(contextActivity: lastActivity) {
            applyCadenceTransition(transition)
        }
        let next = arbiter.state
        let previous = renderedState
        let forced = activityCadence.forcedPoseName(at: now)
        let cadenceVisualChanged = forced != lastRenderedCadencePose
        if next != previous || force || activityChanged || cadenceVisualChanged {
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

    private func applyCadenceTransition(_ transition: CompanionRhythmTransition) {
        switch transition {
        case .requestSceneOutro:
            let scene = CompanionActivityCadence.scenePoseName(for: lastActivity)
            if reduceMotion {
                activityCadence.forceEnterRestIfExitingStuck(sceneName: scene)
            } else {
                overlay?.finishLooping()
            }
            scheduleExitingFallback(sceneName: scene)
        case .resumeAccompany, .restPoseChanged:
            break
        }
    }

    private func scheduleExitingFallback(sceneName: String?) {
        exitingFallbackTask?.cancel()
        exitingFallbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            guard let self, self.activityCadence.phase == .exiting else { return }
            self.activityCadence.forceEnterRestIfExitingStuck(sceneName: sceneName)
            self.synchronize(force: true)
        }
    }

    private func scheduleUpdate() {
        wakeTask?.cancel()
        wakeTask = nil
        var delay = arbiter.secondsUntilUpdate
        if let cadence = activityCadence.nextWakeDelay() {
            if delay == nil || cadence < delay! { delay = cadence }
        }
        guard let delay, delay.isFinite else { return }
        wakeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.001, delay))) }
            catch { return }
            guard let self else { return }
            self.arbiter.update()
            self.synchronize()
        }
    }

    private func render(_ state: PetState, after previous: PetState?) {
        let previewTraveling = previewingPoseId != nil && previewTravel != nil
        if !previewTraveling {
            cancelTravel()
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
        let desktop = PetWindowGeometry.origin(desktopOrigin ?? origin, for: windowSize, in: bounds)
        desktopOrigin = desktop
        overlay.setDesktopFrame(CGRect(origin: desktop, size: windowSize))
        pullBackIfOffscreen(in: bounds)

        if let panicUntil, panicUntil > Date() {
            switch state {
            case .hidden, .dragging: break
            default:
                play(PetPose.semantic("failed", immediate: true))
                if !overlay.isVisible { overlay.orderFrontRegardless() }
                return
            }
        }
        if chatting, state != .hidden, state != .dragging {
            cancelTravel()
            play(PetPose.semantic(heldPose?.name ?? resolvedPose("waiting"), immediate: true))
            overlay.keepAnimating()
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        if let held = heldPose, held.until > Date(), Self.acceptsPose(state) {
            play(PetPose.semantic(held.name, immediate: held.name == "drag"))
            if let travel = previewTravel, walkTask == nil {
                startTravel(right: travel.right, running: travel.running)
            }
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        if holdingFidget {
            clearFidgetHold()
        }
        if previewingPoseId != nil {
            previewingPoseId = nil
            previewTravel = nil
        }
        if case .reaction(let response) = state, let line = lineForReaction?(response) {
            let pose = response == .happy ? DialogueScene.petting.pose : DialogueScene.click.pose
            heldPose = (resolvedPose(pose), Date().addingTimeInterval(6))
            play(PetPose.semantic(heldPose?.name ?? pose))
            let panel = companionBubble ?? CompanionBubblePanel()
            companionBubble = panel
            panel.onActivate = { [weak self] text in self?.onCompanionLine?(text) }
            panel.present(line, above: overlay.frame, in: bounds, seconds: 6,
                          headHeight: overlay.spriteHeadHeight)
            if !overlay.isVisible { overlay.orderFrontRegardless() }
            return
        }
        let now = Date()
        let activityForPose = activityCadence.activityForPose(contextActivity: lastActivity)
        let ambientRest = activityCadence.phase == .rest ? activityCadence.forcedPoseName(at: now) : nil
        lastRenderedCadencePose = ambientRest
        let pose = poseDirector.pose(state: state, idleSeconds: effectiveIdleSeconds(), activity: activityForPose, now: now,
                                     ambientRestPose: ambientRest)
        lockFiniteFidget(ifNeeded: pose, state: state)
        play(pose, now: now)
        if let travel = Self.travelIntent(state: state, pose: pose, blocksTravel: blocksTravel) {
            startTravel(right: travel.right, running: travel.running)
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

    private func startTravel(right: Bool, running: Bool) {
        guard !chatting else { return }
        travelGeneration += 1
        let token = travelGeneration
        walkTask?.cancel()
        walkTask = nil
        if let originX = desktopOrigin?.x,
           let width = screenForDesktop()?.visibleFrame.width {
            gaitOriginX = originX
            gaitBudget = BocchiLoopTable.travelBudget(running: running, screenWidth: width)
        } else {
            gaitOriginX = nil
            gaitBudget = nil
        }
        guard !reduceMotion else { return }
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
                guard self.advanceTravel(right: right, running: running, generation: token)
                else { return }
            }
        }
    }

    private func advanceTravel(right: Bool, running: Bool, generation: Int) -> Bool {
        guard travelGeneration == generation,
              let origin = desktopOrigin, let bounds = screenForDesktop()?.visibleFrame,
              let overlay else { return false }
        guard overlay.isAdvancingGait else { return true }
        if let startX = gaitOriginX, let budget = gaitBudget, abs(origin.x - startX) >= budget {
            overlay.finishLooping()
            return false
        }
        let proposed = CGPoint(x: origin.x + (right ? (running ? 8 : 2) : (running ? -8 : -2)), y: origin.y)
        let next = PetWindowGeometry.origin(proposed, for: windowSize, in: bounds)
        guard origin != next else {
            overlay.finishLooping()
            return false
        }
        desktopOrigin = next
        overlay.setFrameOrigin(next)
        return true
    }

    private func clipFinished(_ name: String?) {
        if activityCadence.shouldSuppressClipFinish(for: name) { return }
        if activityCadence.phase == .exiting,
           let name, CompanionActivityCadence.scenePoseNames.contains(name) {
            exitingFallbackTask?.cancel()
            exitingFallbackTask = nil
            activityCadence.sceneOutroFinished(sceneName: name)
            if started { synchronize(force: true) }
            return
        }
        if activityCadence.phase == .rest {
            if let name, CompanionRestTiming.isOncePose(name) {
                activityCadence.notifyRestClipFinished(name)
                if started { synchronize(force: true) }
            }
            return
        }
        if previewingPoseId != nil {
            previewingPoseId = nil
            previewTravel = nil
            fidgetReleaseTask?.cancel()
            fidgetReleaseTask = nil
            heldPose = nil
            holdingFidget = false
            cancelTravel()
            if started { synchronize(force: true) }
            return
        }
        fidgetReleaseTask?.cancel()
        fidgetReleaseTask = nil
        poseDirector.clearFidget()
        holdingFidget = false
        if name == "jumping" {
            heldPose = nil
            if started { synchronize(force: true) }
            return
        }
        guard PetClipPolicy.timedLoopSeconds(for: name) != nil else { return }
        if PetPoseDirector.shouldCheerJump(after: name, roll: Double.random(in: 0..<1)) {
            heldPose = (resolvedPose("jumping"), Date().addingTimeInterval(4))
            if started { synchronize(force: true) }
            return
        }
        heldPose = nil
        if started { synchronize(force: true) }
        overlay?.restartPlayback()
    }

    private func cancelTravel() {
        travelGeneration += 1
        walkTask?.cancel()
        walkTask = nil
        gaitOriginX = nil
        gaitBudget = nil
    }

    private func play(_ pose: PetPose, now: Date = Date()) {
        let sustain = activityCadence.sustainSceneLoop(now: now)
        let rest = activityCadence.phase == .rest
        let exiting = activityCadence.phase == .exiting
        let playback = PetClipPlaybackOptions.forState(pose.stateName, companionSustain: sustain, restPeriod: rest,
                                                       companionExiting: exiting)
        overlay?.play(pose.action, facingRight: pose.facingRight, reaction: pose.reaction,
                      stateName: pose.stateName, immediate: pose.immediate, playback: playback)
    }

    private func pullBackIfOffscreen(in bounds: CGRect) {
        guard !chatting, let origin = desktopOrigin else { return }
        let safe = PetWindowGeometry.origin(origin, for: windowSize, in: bounds)
        guard origin != safe else { return }
        desktopOrigin = safe
        overlay?.setFrameOrigin(safe)
        persistPosition()
    }

    private func startMusicLoop() {
        guard musicTask == nil, started else { return }
        musicTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let wait: TimeInterval
                if self.music.isListening, self.lastActivity == .music {
                    wait = max(0.001, self.activityCadence.nextWakeDelay() ?? CompanionActivityCadence.musicSwitchMin)
                } else if self.music.isListening {
                    let now = self.musicClock()
                    wait = max(0.001, (self.music.deadline ?? now + self.music.interval) - now)
                } else {
                    return
                }
                do { try await Task.sleep(for: .seconds(wait)) }
                catch { return }
                guard self.music.isListening else { return }
                if self.lastActivity == .music {
                    if self.activityCadence.consumeMusicSwitch(at: Date()) {
                        _ = self.poseDirector.advanceCompanionMusic()
                        self.synchronize(force: true)
                    }
                } else if self.music.advance(now: self.musicClock()) {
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
        if reduce { tightenFidgetHoldForReduceMotion() }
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
    }
}
