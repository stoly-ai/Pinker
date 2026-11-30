import Foundation

enum CompanionRhythmPhase: Equatable {
    /// 入场后持续循环情境中段，满 10 分钟进入 exiting。
    case accompany
    /// 关闭长循环，等待当前情境片段自然播完离场段。
    case exiting
    /// 满 4 分钟原地休息（概率小动作），结束后若情境未变回到 accompany。
    case rest
}

/// 五大情境统一 10 分钟伴随 + 4 分钟原地休息；纯逻辑可单测。
struct CompanionActivityCadence {
    static let accompanyDuration: TimeInterval = 10 * 60
    static let restDuration: TimeInterval = 4 * 60
    static let musicSwitchMin: TimeInterval = 60
    static let musicSwitchMax: TimeInterval = 120

    static let restBaseWeights: [String: Int] = [
        "idle": 50, "waiting": 10, "eat": 7, "play_phone": 6, "watch_tv": 5,
        "play_game": 5, "review": 5, "strumming_guitar": 3, "strumming_guitar_2": 3,
        "play_guitar": 2, "waving": 2, "jumping": 1, "failed": 1,
    ]

    static let forbiddenRestPoses: Set<String> = [
        "walk_left", "run_left", "run_right", "walk", "run", "drag",
    ]

    private(set) var boundActivity: CompanionActivity?
    private(set) var phase: CompanionRhythmPhase = .accompany
    private var phaseStartedAt: Date?
    private var musicNextSwitchAt: Date?
    private var musicGap: TimeInterval = musicSwitchMin

    private var restPose: String?
    private var restPoseUntil: Date?
    private var restCooldownUntil: Date?
    private var pendingAfterOnce: Bool = false

    private let random: () -> Double
    private let now: () -> Date

    init(random: @escaping () -> Double = { Double.random(in: 0..<1) },
         now: @escaping () -> Date = { Date() }) {
        self.random = random
        self.now = now
    }

    mutating func resetAll() {
        boundActivity = nil
        phase = .accompany
        phaseStartedAt = nil
        musicNextSwitchAt = nil
        clearRestPick()
    }

  mutating func adopt(contextActivity: CompanionActivity) {
        guard Self.isCompanionActivity(contextActivity) else {
            if contextActivity == .none { resetAll() }
            return
        }
        if boundActivity != contextActivity {
            boundActivity = contextActivity
            phase = .accompany
            phaseStartedAt = now()
            musicNextSwitchAt = nil
            clearRestPick()
            scheduleMusicSwitch()
        }
    }

    mutating func tick(contextActivity: CompanionActivity) -> CompanionRhythmTransition? {
        guard Self.isCompanionActivity(contextActivity),
              boundActivity == contextActivity else {
            return nil
        }
        let current = now()
        switch phase {
        case .accompany:
            if let started = phaseStartedAt,
               current.timeIntervalSince(started) >= Self.accompanyDuration {
                phase = .exiting
                return .requestSceneOutro
            }
        case .exiting:
            break
        case .rest:
            if let started = phaseStartedAt,
               current.timeIntervalSince(started) >= Self.restDuration {
                phase = .accompany
                phaseStartedAt = current
                clearRestPick()
                scheduleMusicSwitch()
                return .resumeAccompany
            }
            if let until = restCooldownUntil, current >= until {
                _ = pickRestPose(at: current)
                return .restPoseChanged
            }
            if let until = restPoseUntil, current >= until {
                if restPose == "idle" || restPose == "waiting" {
                    _ = pickRestPose(at: current)
                } else {
                    restPose = "idle"
                    restPoseUntil = current.addingTimeInterval(restIdleGap())
                }
                return .restPoseChanged
            }
            if restPose == nil {
                _ = pickRestPose(at: current)
                return .restPoseChanged
            }
        }
        return nil
    }

    mutating func forceEnterRestIfExitingStuck(sceneName: String?) {
        guard phase == .exiting else { return }
        sceneOutroFinished(sceneName: sceneName ?? "watch_tv")
    }

    mutating func sceneOutroFinished(sceneName: String?) {
        guard phase == .exiting, sceneName != nil else { return }
        phase = .rest
        phaseStartedAt = now()
        clearRestPick()
        _ = pickRestPose(at: now())
    }

    mutating func notifyRestClipFinished(_ name: String?) {
        guard phase == .rest, let name else { return }
        if CompanionRestTiming.isOncePose(name) {
            pendingAfterOnce = true
            restPose = "idle"
            restPoseUntil = nil
            restCooldownUntil = now().addingTimeInterval(restIdleGap())
            return
        }
        if CompanionRestTiming.isTimedMini(name) {
            restPose = "idle"
            restPoseUntil = now().addingTimeInterval(restIdleGap())
            restCooldownUntil = nil
            pendingAfterOnce = false
        }
    }

    func sustainSceneLoop(now current: Date = Date()) -> Bool {
        guard let boundActivity, Self.isCompanionActivity(boundActivity) else { return false }
        return phase == .accompany
    }

    func activityForPose(contextActivity: CompanionActivity) -> CompanionActivity {
        guard Self.isCompanionActivity(contextActivity),
              boundActivity == contextActivity else {
            return contextActivity
        }
        switch phase {
        case .accompany, .exiting: return contextActivity
        case .rest: return .none
        }
    }

    func restHoldDeadline(at current: Date = Date()) -> Date? {
        guard phase == .rest else { return nil }
        if let until = restPoseUntil, current < until { return until }
        if let until = restCooldownUntil, current < until { return until }
        return nil
    }

    func forcedPoseName(at current: Date = Date()) -> String? {
        guard phase == .rest else { return nil }
        if let until = restPoseUntil, current >= until {
            return "idle"
        }
        if let cooldown = restCooldownUntil, current < cooldown {
            return restPose ?? "idle"
        }
        return restPose
    }

    func shouldSuppressClipFinish(for name: String?) -> Bool {
        guard let name, sustainSceneLoop() else { return false }
        return Self.scenePoseNames.contains(name)
    }

    func nextWakeDelay(now current: Date = Date()) -> TimeInterval? {
        var best: TimeInterval?
        func consider(_ candidate: TimeInterval?) {
            guard let candidate, candidate.isFinite, candidate > 0 else { return }
            if best == nil || candidate < best! { best = candidate }
        }
        if phase == .accompany, let started = phaseStartedAt {
            consider(Self.accompanyDuration - current.timeIntervalSince(started))
        }
        if phase == .rest, let started = phaseStartedAt {
            consider(Self.restDuration - current.timeIntervalSince(started))
        }
        if phase == .accompany, boundActivity == .music, let next = musicNextSwitchAt {
            consider(next.timeIntervalSince(current))
        }
        if phase == .rest {
            if let until = restPoseUntil { consider(until.timeIntervalSince(current)) }
            if let until = restCooldownUntil { consider(until.timeIntervalSince(current)) }
        }
        return best
    }

    mutating func consumeMusicSwitch(at current: Date = Date()) -> Bool {
        guard phase == .accompany, boundActivity == .music,
              let due = musicNextSwitchAt, current >= due else { return false }
        scheduleMusicSwitch(from: current)
        return true
    }

    static func isCompanionActivity(_ activity: CompanionActivity) -> Bool {
        switch activity {
        case .working, .video, .music, .browsing, .gaming: true
        case .none: false
        }
    }

    static let scenePoseNames: Set<String> = [
        "watch_tv", "play_game", "review", "play_phone",
        "strumming_guitar", "strumming_guitar_2", "play_guitar",
    ]

    static func scenePoseName(for activity: CompanionActivity) -> String? {
        switch activity {
        case .video: "watch_tv"
        case .gaming: "play_game"
        case .working: "review"
        case .browsing: "play_phone"
        case .music: "strumming_guitar"
        case .none: nil
        }
    }

    static func avoidedPoses(for activity: CompanionActivity) -> Set<String> {
        switch activity {
        case .video: ["watch_tv"]
        case .gaming: ["play_game"]
        case .working: ["review"]
        case .browsing: ["play_phone"]
        case .music: ["strumming_guitar", "strumming_guitar_2", "play_guitar"]
        case .none: []
        }
    }

    static func adjustedRestWeights(excluding activity: CompanionActivity) -> [String: Int] {
        var weights = restBaseWeights
        let avoided = avoidedPoses(for: activity)
        var toIdle = 0
        for pose in avoided {
            toIdle += weights.removeValue(forKey: pose) ?? 0
        }
        weights["idle", default: 0] += toIdle
        return weights
    }

    static func totalWeight(_ weights: [String: Int]) -> Int {
        weights.values.reduce(0, +)
    }

    static func pickRestPose(weights: [String: Int], roll: Double) -> String {
        let target = Int(roll * Double(totalWeight(weights)))
        var acc = 0
        for key in weights.keys.sorted() {
            acc += weights[key] ?? 0
            if target < acc { return key }
        }
        return "idle"
    }

    private mutating func scheduleMusicSwitch(from current: Date? = nil) {
        let base = current ?? now()
        musicGap = Self.musicSwitchMin + random() * (Self.musicSwitchMax - Self.musicSwitchMin)
        musicNextSwitchAt = base.addingTimeInterval(musicGap)
    }

    private mutating func clearRestPick() {
        restPose = nil
        restPoseUntil = nil
        restCooldownUntil = nil
        pendingAfterOnce = false
    }

  @discardableResult
    private mutating func pickRestPose(at current: Date) -> CompanionRhythmTransition {
        pendingAfterOnce = false
        restCooldownUntil = nil
        let weights = Self.adjustedRestWeights(excluding: boundActivity ?? .none)
        let name = Self.pickRestPose(weights: weights, roll: random())
        restPose = name
        let timing = CompanionRestTiming.duration(for: name, random: random)
        switch timing {
        case .hold(let interval):
            restPoseUntil = current.addingTimeInterval(interval)
        case .timedMini(let interval):
            restPoseUntil = current.addingTimeInterval(interval)
        case .once:
            restPoseUntil = current.addingTimeInterval(CompanionRestTiming.onceFallbackSeconds)
        }
        return .restPoseChanged
    }

    private func restIdleGap() -> TimeInterval {
        25 + random() * 15
    }
}

enum CompanionRhythmTransition: Equatable {
    case requestSceneOutro
    case resumeAccompany
    case restPoseChanged
}

enum CompanionRestTiming {
    case hold(TimeInterval)
    case timedMini(TimeInterval)
    case once

    static let onceFallbackSeconds: TimeInterval = 4

    static func isOncePose(_ name: String) -> Bool {
        name == "waving" || name == "jumping"
    }

    static func isTimedMini(_ name: String) -> Bool {
        switch name {
        case "eat", "play_phone", "watch_tv", "play_game", "review",
             "strumming_guitar", "strumming_guitar_2", "play_guitar", "failed":
            true
        default: false
        }
    }

    static func duration(for name: String, random: () -> Double) -> CompanionRestTiming {
        switch name {
        case "idle", "waiting":
            return .hold(25 + random() * 15)
        case "waving", "jumping":
            return .once
        case "eat", "play_phone", "watch_tv", "play_game", "review",
             "strumming_guitar", "strumming_guitar_2", "play_guitar", "failed":
            return .timedMini(8 + random() * 4)
        default:
            return .hold(25 + random() * 15)
        }
    }
}