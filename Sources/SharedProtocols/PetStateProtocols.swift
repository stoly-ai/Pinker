import CoreGraphics
import Foundation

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

enum PetPauseReason: Equatable, Hashable, Sendable {
    case screenLock
    case displaySleep
    case screenSaver
    case focusHidden
}

enum PetStateEvent: Equatable, Sendable {
    /// P0 remains active while any pause reason is active.
    case systemPauseChanged(reason: PetPauseReason, isPaused: Bool)
    case displaysChanged
    /// The first phase entering P1 captures the interrupted state.
    case aiPhaseChanged(interactionID: UUID, phase: PetAIPhase)
    /// Ending the active interaction restores the interrupted state. Stale IDs are ignored.
    case aiInteractionEnded(interactionID: UUID)
    case contextChanged(PetContextSignal?)
    case tapped
    case petted
    case dragBegan
    case dragged(screenLocation: CGPoint)
    case dragEnded(screenLocation: CGPoint)
    case sideHide(edge: PetScreenEdge)
    case sidePeek
    case sidePeekEnded
    case returnToDesktop
}
