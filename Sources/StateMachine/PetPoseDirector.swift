import Foundation

struct PetPose: Equatable {
    var action: PetAction
    var facingRight: Bool = false
    var reaction: PetStandardAction? = nil
    var stateName: String? = nil
    var immediate: Bool = false

    static func named(_ name: String, immediate: Bool = false) -> PetPose {
        semantic(name, immediate: immediate)
    }

    /// Named v2 clips first; atlas packs fall through to the semantic `PetAction`.
    static func semantic(_ name: String, facingRight: Bool = false, immediate: Bool = false) -> PetPose {
        switch name {
        case "idle":
            return PetPose(action: .idle, stateName: "idle", immediate: immediate)
        case "waving":
            return PetPose(action: .talk, reaction: .waving, stateName: "waving", immediate: immediate)
        case "jumping":
            return PetPose(action: .drag, reaction: .jumping, stateName: "jumping", immediate: immediate)
        case "failed":
            return PetPose(action: .talk, reaction: .failed, stateName: "failed", immediate: immediate)
        case "waiting":
            return PetPose(action: .media, reaction: .waiting, stateName: "waiting", immediate: immediate)
        case "review":
            return PetPose(action: .work, reaction: .review, stateName: "review", immediate: immediate)
        case "watch_tv", "play_phone", "eat", "play_game", "play_guitar",
             "strumming_guitar", "strumming_guitar_2":
            return PetPose(action: .media, reaction: name == "watch_tv" ? nil : .waiting,
                           stateName: name, immediate: immediate)
        case "drag":
            return PetPose(action: .drag, stateName: "drag", immediate: true)
        case "run_left":
            return PetPose(action: .walk, facingRight: false, stateName: "run_left", immediate: immediate)
        case "run_right":
            return PetPose(action: .walk, facingRight: true, stateName: "run_right", immediate: immediate)
        case "walk_left":
            return PetPose(action: .walk, facingRight: facingRight, stateName: "walk_left", immediate: immediate)
        default:
            return PetPose(action: .idle, stateName: name, immediate: immediate)
        }
    }
}

/// Maps the 5-level arbiter state plus HID idle / app category onto Bocchi v2 clips.
struct PetPoseDirector {
    private(set) var musicPose = PetPose.named("strumming_guitar")
    private var musicLightRounds = 0
    private var musicUntilSolo: Int
    private var onSolo = false
    private var fidgetPose: PetPose?
    private let random: () -> Double

    static let waitingAfter: TimeInterval = 150
    static let awayAfter: TimeInterval = 5 * 60
    static let browsingAfter: TimeInterval = 60
    static let cheerJumpChance = 0.35
    static let cheerJumpAfter: Set<String> = ["play_game", "play_phone", "play_guitar"]

    init(random: @escaping () -> Double = { Double.random(in: 0..<1) }, firstSoloAfter: Int = 4) {
        self.random = random
        musicUntilSolo = Self.clampedSolo(firstSoloAfter)
    }

    mutating func resetMusic() {
        musicLightRounds = 0
        musicUntilSolo = nextSoloGap()
        onSolo = false
        musicPose = PetPose.named("strumming_guitar")
    }

    mutating func tickMusic() -> PetPose {
        if onSolo {
            onSolo = false
            musicPose = PetPose.named(random() < 0.5 ? "strumming_guitar" : "strumming_guitar_2")
            return musicPose
        }
        if musicLightRounds + 1 >= musicUntilSolo {
            musicLightRounds = 0
            musicUntilSolo = nextSoloGap()
            onSolo = true
            musicPose = PetPose.named("play_guitar")
            return musicPose
        }
        musicLightRounds += 1
        musicPose = PetPose.named(musicLightRounds.isMultiple(of: 2) ? "strumming_guitar_2" : "strumming_guitar")
        return musicPose
    }

    mutating func advanceCompanionMusic() -> PetPose {
        let current = musicPose.stateName ?? "strumming_guitar"
        let roll = random()
        let next: String
        switch current {
        case "strumming_guitar":
            next = roll < 0.85 ? "strumming_guitar_2" : "play_guitar"
        case "strumming_guitar_2":
            next = roll < 0.85 ? "strumming_guitar" : "play_guitar"
        case "play_guitar":
            next = roll < 0.5 ? "strumming_guitar" : "strumming_guitar_2"
        default:
            next = "strumming_guitar_2"
        }
        musicPose = PetPose.named(next)
        return musicPose
    }

    mutating func pose(state: PetState, idleSeconds: TimeInterval, activity: CompanionActivity,
              now: Date, calendar: Calendar = .current, ambientRestPose: String? = nil) -> PetPose {
        if scenePose(activity) != nil || state != .idle(.daydreaming) {
            fidgetPose = nil
        }
        switch state {
        case .hidden:
            return PetPose.named("idle")
        case .dragging:
            return PetPose.semantic("drag", immediate: true)
        case .reaction(.wave):
            return PetPose.named("waving")
        case .reaction(.happy):
            return PetPose.named("jumping")
        case .reaction(.surprised):
            return PetPose.named("failed")
        case .reaction(.landed), .reaction(.returned):
            return PetPose.named("idle")
        case .ai(.listening):
            return PetPose.named("waiting")
        case .ai(.thinking), .ai(.runningTool):
            return PetPose.named("review")
        case .ai(.speaking):
            return PetPose.named("waving")
        case .context:
            return ambient(state: .idle(.breathing), idleSeconds: idleSeconds, activity: activity,
                           now: now, calendar: calendar, ambientRestPose: ambientRestPose)
        case .idle(.walking(let right)):
            if let ambientRestPose { return PetPose.named(ambientRestPose) }
            if let scene = scenePose(activity) { return scene }
            if Self.isLateNight(now, calendar: calendar), idleSeconds >= Self.awayAfter {
                return PetPose.named("waiting")
            }
            return PetPose(action: .walk, facingRight: right)
        case .idle(.running(let right)):
            if let ambientRestPose { return PetPose.named(ambientRestPose) }
            if let scene = scenePose(activity) { return scene }
            if Self.isLateNight(now, calendar: calendar), idleSeconds >= Self.awayAfter {
                return PetPose.named("waiting")
            }
            return PetPose.semantic(right ? "run_right" : "run_left")
        case .idle(.breathing), .idle(.daydreaming):
            return ambient(state: state, idleSeconds: idleSeconds, activity: activity, now: now, calendar: calendar,
                           ambientRestPose: ambientRestPose)
        }
    }

    mutating func clearFidget() {
        fidgetPose = nil
    }

    private func scenePose(_ activity: CompanionActivity) -> PetPose? {
        switch activity {
        case .working: PetPose.named("review")
        case .video: PetPose.named("watch_tv")
        case .music: musicPose
        case .browsing: PetPose.named("play_phone")
        case .gaming: PetPose.named("play_game")
        case .none: nil
        }
    }

    private mutating func ambient(state: PetState, idleSeconds: TimeInterval, activity: CompanionActivity,
                         now: Date, calendar: Calendar, ambientRestPose: String?) -> PetPose {
        if let ambientRestPose { return PetPose.named(ambientRestPose) }
        if let scene = scenePose(activity) { return scene }
        if Self.isLateNight(now, calendar: calendar) {
            if idleSeconds >= Self.awayAfter { return PetPose.named("waiting") }
            if case .idle(.daydreaming) = state { return fidget() }
            return PetPose.named("idle")
        }
        if idleSeconds >= Self.awayAfter { return PetPose.named("play_game") }
        if idleSeconds >= Self.waitingAfter { return PetPose.named("waiting") }
        if idleSeconds >= Self.browsingAfter { return PetPose.named("play_phone") }
        if case .idle(.daydreaming) = state { return fidget() }
        return PetPose.named("idle")
    }

    static func shouldCheerJump(after name: String?, roll: Double) -> Bool {
        guard let name, cheerJumpAfter.contains(name) else { return false }
        return roll < cheerJumpChance
    }

    private mutating func fidget() -> PetPose {
        if let fidgetPose { return fidgetPose }
        let roll = random()
        let pose: PetPose
        if roll < 0.08 { pose = PetPose.named("jumping") }
        else if roll < 0.18 { pose = PetPose.named("eat") }
        else if roll < 0.28 { pose = PetPose.named("play_guitar") }
        else if roll < 0.38 { pose = PetPose.named("watch_tv") }
        else if roll < 0.48 { pose = PetPose.named("play_game") }
        else if roll < 0.58 { pose = PetPose.named("play_phone") }
        else if roll < 0.79 { pose = PetPose.named("strumming_guitar") }
        else { pose = PetPose.named("strumming_guitar_2") }
        fidgetPose = pose
        return pose
    }

    private func nextSoloGap() -> Int {
        Self.clampedSolo(3 + Int(random() * 3))
    }

    private static func clampedSolo(_ value: Int) -> Int {
        min(max(value, 3), 5)
    }

    static func isLateNight(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        return hour > 23 || (hour == 23 && minute >= 30) || hour < 3
    }
}

/// One music-listening session. Ambient polls must not reset `deadline`.
struct MusicRotation {
    var interval: TimeInterval = 3
    private(set) var deadline: TimeInterval?

    var isListening: Bool { deadline != nil }

    enum Event: Equatable { case entered, exited, unchanged }

    mutating func setListening(_ listening: Bool, now: TimeInterval) -> Event {
        if listening {
            guard deadline == nil else { return .unchanged }
            deadline = now + interval
            return .entered
        }
        guard deadline != nil else { return .unchanged }
        deadline = nil
        return .exited
    }

    mutating func advance(now: TimeInterval) -> Bool {
        guard let due = deadline, now >= due else { return false }
        deadline = now + interval
        return true
    }
}
