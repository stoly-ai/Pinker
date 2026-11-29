import Foundation

enum PetIdleBehavior: Equatable {
    case breathing, walking(right: Bool), running(right: Bool), daydreaming
}

enum PetReaction: Equatable {
    case wave, surprised, happy, landed, returned

    var bubble: String? {
        switch self {
        case .wave, .surprised, .happy: nil
        case .landed, .returned: nil
        }
    }
}

enum PetState: Equatable {
    case hidden
    case ai(PetAIPhase)
    case reaction(PetReaction)
    case dragging
    case sideHide(PetScreenEdge)
    case sidePeek(PetScreenEdge)
    case context(PetContextSignal)
    case idle(PetIdleBehavior)

    var priority: PetStatePriority {
        switch self {
        case .hidden: .hidden
        case .ai: .aiInteraction
        case .reaction, .dragging, .sideHide, .sidePeek: .physicalInteraction
        case .context: .context
        case .idle: .idle
        }
    }

    var edge: PetScreenEdge? {
        switch self {
        case .sideHide(let edge), .sidePeek(let edge): edge
        default: nil
        }
    }
}

struct PetStateArbiter {
    private struct Interaction {
        var id: UUID
        var phase: PetAIPhase
        let interrupted: PetState
    }

    private let now: () -> TimeInterval
    private let random: () -> Double
    private var pauses: [PetPauseReason: Int] = [:]
    private var pauseStart: TimeInterval?
    private var pausedDuration: TimeInterval = 0
    private var ai: Interaction?
    // Late phase events can arrive at any time during this arbiter's lifetime.
    private var retiredAI: Set<UUID> = []
    private var activity: PetState?
    private var activityDeadline: TimeInterval?
    private var idle: PetIdleBehavior = .breathing
    private var idleDeadline: TimeInterval
    private var context: PetContextSignal?
    private var candidateContext: PetContextSignal?
    private var contextDeadline: TimeInterval?

    private(set) var dragLocation: CGPoint?
    private(set) var displayRevision = 0

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.now = now
        self.random = random
        idleDeadline = now()
        idleDeadline += delay(10, 20)
    }

    var state: PetState {
        if !pauses.isEmpty { return .hidden }
        if let ai { return .ai(ai.phase) }
        return baseState
    }

    var secondsUntilUpdate: TimeInterval? {
        guard pauseStart == nil else { return nil }
        let idleTime = activity == nil && context == nil ? idleDeadline : nil
        return [activityDeadline, contextDeadline, idleTime].compactMap { $0 }.min()
            .map { max(0, $0 - time) }
    }

    private var time: TimeInterval { (pauseStart ?? now()) - pausedDuration }

    private var baseState: PetState {
        if let activity { return activity }
        if let context { return .context(context) }
        return .idle(idle)
    }

    mutating func handle(_ event: PetStateEvent) {
        // System and AI transitions still need to be accepted while hidden.
        switch event {
        case .systemPauseChanged(let reason, let isPaused):
            changePause(reason, isPaused: isPaused)
            return
        case .displaysChanged:
            displayRevision &+= 1
            return
        case .aiPhaseChanged(let id, let phase):
            guard !retiredAI.contains(id) else { return }
            if let old = ai?.id, old != id { retiredAI.insert(old) }
            ai = Interaction(id: id, phase: phase, interrupted: ai?.interrupted ?? baseState)
            updateClock()
            return
        case .aiInteractionEnded(let id):
            guard let interaction = ai, interaction.id == id else { return }
            restore(interaction.interrupted)
            ai = nil
            retiredAI.insert(id)
            updateClock()
            return
        case .contextChanged(let signal):
            guard signal != candidateContext else { return }
            candidateContext = signal
            contextDeadline = signal == context ? nil : time + (signal == nil ? 5 : 20)
            return
        case .returnToDesktop:
            // The menu can recover a docked position while the window itself is hidden.
            if ai == nil, activity?.edge != nil { setActivity(.reaction(.returned), duration: 0.85) }
            return
        default: break
        }

        guard pauses.isEmpty, ai == nil else { return }
        switch event {
        case .tapped:
            if activity?.edge != nil {
                setActivity(.reaction(.returned), duration: 0.85)
            } else if activity != .dragging {
                setActivity(.reaction(.wave), duration: 0.9)
            }
        case .petted:
            if activity?.edge == nil, activity != .dragging {
                setActivity(.reaction(.happy), duration: 1.15)
            }
        case .dragBegan:
            guard activity?.edge == nil else { return }
            setActivity(.dragging)
        case .dragged(let point):
            guard activity == .dragging else { return }
            dragLocation = point
        case .dragEnded(let point):
            guard activity == .dragging else { return }
            dragLocation = point
            setActivity(.reaction(.landed), duration: 0.55)
        case .sideHide(let edge):
            setActivity(.sideHide(edge), duration: delay(180, 360))
        case .sidePeek:
            if case .sideHide(let edge) = activity { beginPeek(edge) }
        case .sidePeekEnded:
            if case .sidePeek(let edge) = activity {
                setActivity(.sideHide(edge), duration: delay(180, 360))
            }
        case .systemPauseChanged, .displaysChanged, .aiPhaseChanged, .aiInteractionEnded,
             .contextChanged, .returnToDesktop:
            break
        }
    }

    mutating func update() {
        guard pauseStart == nil else { return }
        let instant = time
        if let deadline = contextDeadline, instant >= deadline {
            contextDeadline = nil
            context = candidateContext
            if context != nil, case .sideHide(let edge) = activity { beginPeek(edge) }
        }
        if let deadline = activityDeadline, instant >= deadline {
            switch activity {
            case .sideHide(let edge): beginPeek(edge)
            case .sidePeek(let edge): setActivity(.sideHide(edge), duration: delay(180, 360))
            default: setActivity(nil)
            }
        }
        guard activity == nil, context == nil, instant >= idleDeadline else { return }
        switch idle {
        case .breathing:
            switch unitRandom() {
            case ..<0.40:
                let right = unitRandom() < 0.5
                idle = unitRandom() < 0.25 ? .running(right: right) : .walking(right: right)
            case ..<0.72:
                idle = .daydreaming
            default: break
            }
            switch idle {
            case .walking, .running: idleDeadline = instant + delay(2, 4)
            case .daydreaming: idleDeadline = instant + delay(3, 6)
            case .breathing: idleDeadline = instant + delay(10, 20)
            }
        case .walking, .running, .daydreaming:
            resetIdle()
        }
    }

    private mutating func changePause(_ reason: PetPauseReason, isPaused: Bool) {
        let count = pauses[reason, default: 0]
        if isPaused { pauses[reason] = count + 1 }
        else if count > 1 { pauses[reason] = count - 1 }
        else { pauses.removeValue(forKey: reason) }
        updateClock()
    }

    private mutating func updateClock() {
        let rawTime = now()
        if !pauses.isEmpty || ai != nil {
            if pauseStart == nil { pauseStart = rawTime }
        } else if let started = pauseStart {
            pausedDuration += max(rawTime - started, 0)
            pauseStart = nil
        }
    }

    private mutating func restore(_ previous: PetState) {
        switch previous {
        case .reaction, .dragging, .sideHide, .sidePeek: activity = previous
        case .context(let signal): context = signal
        case .idle(let behavior): idle = behavior
        case .hidden, .ai: break
        }
    }

    private mutating func beginPeek(_ edge: PetScreenEdge) {
        setActivity(.sidePeek(edge), duration: delay(3, 5))
    }

    private mutating func setActivity(_ newActivity: PetState?, duration: TimeInterval? = nil) {
        activity = newActivity
        activityDeadline = duration.map { time + $0 }
        if newActivity == nil, idle != .breathing { resetIdle() }
    }

    private mutating func resetIdle() {
        idle = .breathing
        idleDeadline = time + delay(10, 20)
    }

    private func unitRandom() -> Double {
        let value = random()
        return value.isFinite ? min(max(value, 0), 1.0.nextDown) : 0.5
    }

    private func delay(_ lower: Double, _ upper: Double) -> TimeInterval {
        lower + (upper - lower) * unitRandom()
    }
}
