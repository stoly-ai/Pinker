import Foundation

enum CompanionPace: String, Equatable, CaseIterable {
    case quiet, moderate, off

    var cooldown: TimeInterval? {
        switch self {
        case .quiet: 20 * 60
        case .moderate: 10 * 60
        case .off: nil
        }
    }

    var title: String {
        switch self {
        case .quiet: "安静（约 20 分钟）"
        case .moderate: "适中（约 10 分钟）"
        case .off: "关闭"
        }
    }
}

enum CompanionActivity: Equatable {
    case none, working, video, music, browsing, gaming
}

struct CompanionSample: Equatable {
    var now: Date
    var idleSeconds: TimeInterval
    var activity: CompanionActivity
    var fullscreen: Bool
    var hidden: Bool
    var paused: Bool
    var meeting: Bool
    var pace: CompanionPace
}

/// Decides when a local line may appear. It never reads keystrokes, only idle seconds and categories.
struct CompanionDirector {
    private var activeSince: Date?
    private var lastInputAt: Date?
    private var overworkReady = false
    private var idleSpoken = false
    private var lastCasual: Date?
    private var announcedActivity: CompanionActivity?
    private var pendingActivity: CompanionActivity?
    private var activitySince: Date?
    private var spokenSlots: Set<String>
    private var deferred: (scene: DialogueScene, until: Date)?
    private let store: UserDefaults

    static let activeResetIdle: TimeInterval = 3 * 60
    static let overworkAfter: TimeInterval = 45 * 60
    static let idleLower: TimeInterval = 5 * 60
    static let idleUpper: TimeInterval = 10 * 60
    static let typingGrace: TimeInterval = 3
    static let deferral: TimeInterval = 4
    static let activityDwell: TimeInterval = 20
    static let greetingKey = "PixelPet.companion.spokenSlots"
    static let reviewQuotaKey = "PixelPet.companion.reviewQuota"
    static let maxDailyReviews = 3

    init(defaults: UserDefaults = .standard) {
        store = defaults
        spokenSlots = Set(defaults.stringArray(forKey: Self.greetingKey) ?? [])
    }

    func reviewCountToday(on now: Date, calendar: Calendar = .current) -> Int {
        let day = dayStamp(now, calendar: calendar)
        guard let dict = store.dictionary(forKey: Self.reviewQuotaKey),
              dict["date"] as? String == day,
              let count = dict["count"] as? Int else {
            return 0
        }
        return count
    }

    func canShowReviewBubble(on now: Date, calendar: Calendar = .current) -> Bool {
        reviewCountToday(on: now, calendar: calendar) < Self.maxDailyReviews
    }

    func recordReviewBubbleShown(on now: Date, calendar: Calendar = .current) {
        let day = dayStamp(now, calendar: calendar)
        let next = reviewCountToday(on: now, calendar: calendar) + 1
        store.set(["date": day, "count": next], forKey: Self.reviewQuotaKey)
    }

    private func dayStamp(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    mutating func tick(_ sample: CompanionSample, calendar: Calendar = .current) -> DialogueScene? {
        noteActivity(sample)
        let silenced = sample.pace == .off || sample.meeting || sample.fullscreen || sample.hidden || sample.paused
        if silenced {
            deferred = nil
            return nil
        }
        if let waiting = deferred {
            guard sample.now >= waiting.until else { return nil }
            if sample.idleSeconds < Self.typingGrace {
                deferred = (waiting.scene, sample.now.addingTimeInterval(Self.deferral))
                return nil
            }
            deferred = nil
            if stillWanted(waiting.scene, sample, calendar: calendar), cooldownAllows(waiting.scene, sample) {
                commit(waiting.scene, sample, calendar: calendar)
                return waiting.scene
            }
        }
        guard let scene = choose(sample, calendar: calendar), cooldownAllows(scene, sample) else { return nil }
        if shouldDefer(scene, sample) {
            deferred = (scene, sample.now.addingTimeInterval(Self.deferral))
            return nil
        }
        commit(scene, sample, calendar: calendar)
        return scene
    }

    private mutating func noteActivity(_ sample: CompanionSample) {
        let inputAt = sample.now.addingTimeInterval(-sample.idleSeconds)
        if crossedRest(sample, inputAt: inputAt) {
            overworkReady = false
            deferred = nil
            activeSince = sample.idleSeconds < Self.activeResetIdle
                ? sample.now.addingTimeInterval(-sample.idleSeconds)
                : nil
        } else if activeSince == nil {
            activeSince = sample.now.addingTimeInterval(-min(sample.idleSeconds, Self.overworkAfter))
        }
        if let activeSince, sample.now.timeIntervalSince(activeSince) >= Self.overworkAfter {
            overworkReady = true
            self.activeSince = sample.now
        }
        if sample.idleSeconds < 60 { idleSpoken = false }
        if sample.activity == announcedActivity || sample.activity == .none {
            activitySince = nil
            pendingActivity = nil
        } else if pendingActivity != sample.activity {
            pendingActivity = sample.activity
            activitySince = sample.now
        }
        lastInputAt = inputAt
    }

    /// Idle ≥ 3 minutes now, or a rest between the previous input and this one that the sampler missed.
    private func crossedRest(_ sample: CompanionSample, inputAt: Date) -> Bool {
        if sample.idleSeconds >= Self.activeResetIdle { return true }
        guard let lastInputAt else { return false }
        return inputAt.timeIntervalSince(lastInputAt) >= Self.activeResetIdle
    }

    private func choose(_ sample: CompanionSample, calendar: Calendar) -> DialogueScene? {
        if overworkReady { return .overwork }
        if let slot = timeSlot(sample.now, calendar: calendar), !spokenSlots.contains(slot.key) {
            return slot.scene
        }
        if sample.activity != announcedActivity, let scene = sceneFor(sample.activity),
           let activitySince, sample.now.timeIntervalSince(activitySince) >= Self.activityDwell {
            return scene
        }
        if !idleSpoken, sample.activity != .video,
           (Self.idleLower..<Self.idleUpper).contains(sample.idleSeconds) {
            return .idle
        }
        return nil
    }

    private func stillWanted(_ scene: DialogueScene, _ sample: CompanionSample, calendar: Calendar) -> Bool {
        switch scene {
        case .overwork: return overworkReady
        case .idle: return !idleSpoken && sample.activity != .video
        case .morning, .meal, .lateNight:
            return timeSlot(sample.now, calendar: calendar)?.scene == scene
        case .appWorking, .appVideo, .appMusic, .appBrowsing:
            return sceneFor(sample.activity) == scene
        case .click, .petting: return false
        }
    }

    private func shouldDefer(_ scene: DialogueScene, _ sample: CompanionSample) -> Bool {
        switch scene {
        case .overwork, .idle, .click, .petting: return false
        default: return sample.idleSeconds < Self.typingGrace
        }
    }

    private func cooldownAllows(_ scene: DialogueScene, _ sample: CompanionSample) -> Bool {
        if scene == .overwork { return true }
        guard let cooldown = sample.pace.cooldown else { return false }
        guard let lastCasual else { return true }
        return sample.now.timeIntervalSince(lastCasual) >= cooldown
    }

    private mutating func commit(_ scene: DialogueScene, _ sample: CompanionSample, calendar: Calendar) {
        switch scene {
        case .overwork:
            overworkReady = false
        case .idle:
            idleSpoken = true
            lastCasual = sample.now
        case .appWorking, .appVideo, .appMusic, .appBrowsing:
            announcedActivity = sample.activity
            lastCasual = sample.now
        case .morning, .meal, .lateNight:
            if let slot = timeSlot(sample.now, calendar: calendar) {
                spokenSlots.insert(slot.key)
                store.set(Array(spokenSlots), forKey: Self.greetingKey)
            }
            lastCasual = sample.now
        case .click, .petting:
            break
        }
    }

    private func sceneFor(_ activity: CompanionActivity) -> DialogueScene? {
        switch activity {
        case .none, .gaming: nil
        case .working: .appWorking
        case .video: .appVideo
        case .music: .appMusic
        case .browsing: .appBrowsing
        }
    }

    private func timeSlot(_ date: Date, calendar: Calendar) -> (key: String, scene: DialogueScene)? {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day, let hour = parts.hour else {
            return nil
        }
        let minute = parts.minute ?? 0
        let dayKey = String(format: "%04d-%02d-%02d", year, month, day)
        if (8..<10).contains(hour) { return ("morning-\(dayKey)", .morning) }
        if hour == 12 { return ("lunch-\(dayKey)", .meal) }
        if hour == 18 { return ("dinner-\(dayKey)", .meal) }
        let late = hour > 23 || (hour == 23 && minute >= 30) || hour < 3
        guard late else { return nil }
        let night = hour < 3 ? calendar.date(byAdding: .day, value: -1, to: date) ?? date : date
        let nightParts = calendar.dateComponents([.year, .month, .day], from: night)
        let nightKey = String(format: "%04d-%02d-%02d", nightParts.year ?? year, nightParts.month ?? month, nightParts.day ?? day)
        return ("late-\(nightKey)", .lateNight)
    }
}
