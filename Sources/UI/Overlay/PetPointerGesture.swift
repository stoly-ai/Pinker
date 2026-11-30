import CoreGraphics
import Foundation

struct PetPointerGesture {
    enum Outcome: Equatable { case tap, pet, beginDrag, moveDrag, endDrag }

    static let holdPetSeconds: TimeInterval = 0.28

    private let start: CGPoint
    private let downAt: TimeInterval
    private let head: CGRect?
    private var turnX: CGFloat
    private var strokeDirection: CGFloat = 0
    private var reversals = 0
    private var dragging = false
    private var petted = false
    private var moved = false

    init(start: CGPoint, at time: TimeInterval, head: CGRect?) {
        self.start = start
        downAt = time
        self.head = head
        turnX = start.x
    }

    mutating func move(to point: CGPoint, at time: TimeInterval) -> Outcome? {
        if dragging { return .moveDrag }
        if petted { return nil }
        let distance = hypot(point.x - start.x, point.y - start.y)
        if distance >= 7 { moved = true }
        if let pet = holdPet(at: point, time: time) { return pet }
        if let head, head.contains(point) {
            let delta = point.x - turnX
            if abs(delta) >= 6 {
                let direction: CGFloat = delta < 0 ? -1 : 1
                if strokeDirection != 0 && direction != strokeDirection { reversals += 1 }
                strokeDirection = direction
                turnX = point.x
            }
            if reversals >= 2, time - downAt >= 0.15 {
                petted = true
                return .pet
            }
            // Keep small back-and-forth strokes inside the head out of the drag path.
            if distance < 24 { return nil }
        }
        guard distance >= 7, time - downAt >= 0.25 else { return nil }
        dragging = true
        return .beginDrag
    }

    /// Holding still on the head also counts as petting; mouse-dragged may never fire.
    mutating func poll(at point: CGPoint, time: TimeInterval) -> Outcome? {
        if dragging || petted { return nil }
        return holdPet(at: point, time: time)
    }

    func end(at point: CGPoint, time: TimeInterval) -> Outcome? {
        if dragging { return .endDrag }
        if petted { return nil }
        if head != nil, hypot(point.x - start.x, point.y - start.y) < 24,
           time - downAt >= Self.holdPetSeconds {
            return .pet
        }
        guard !moved, hypot(point.x - start.x, point.y - start.y) < 7,
              time - downAt < 0.5 else { return nil }
        return .tap
    }

    private mutating func holdPet(at point: CGPoint, time: TimeInterval) -> Outcome? {
        guard head != nil, hypot(point.x - start.x, point.y - start.y) < 24,
              time - downAt >= Self.holdPetSeconds else { return nil }
        petted = true
        return .pet
    }
}
