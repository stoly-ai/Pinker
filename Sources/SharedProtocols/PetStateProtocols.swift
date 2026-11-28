import CoreGraphics

enum PetStatePriority: Int, CaseIterable, Comparable, Sendable {
    case hidden = 0
    case aiInteraction = 1
    case physicalInteraction = 2
    case context = 3
    case idle = 4

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum PetContextSignal: Equatable, Sendable {
    case working
    case watchingVideo
    case listeningToMusic
}

enum PetScreenEdge: Equatable, Sendable {
    case left
    case right
}

enum PetAIPhase: Equatable, Sendable {
    case listening
    case thinking
    case speaking
    case runningTool
}

enum PetStateEvent: Equatable, Sendable {
    case focusModeChanged(isEnabled: Bool)
    case screenLockChanged(isLocked: Bool)
    case displaysChanged
    case aiPhaseChanged(PetAIPhase?)
    case contextChanged(PetContextSignal?)
    case tapped
    case petted
    case dragBegan
    case dragged(screenLocation: CGPoint)
    case dragEnded(screenLocation: CGPoint)
    case sideHideRequested(PetScreenEdge)
    case sidePeekRequested
    case sidePeekEnded
    case sideHideExited
}
