import CoreGraphics

enum PetWindowGeometry {
    static let desktopSize = CGSize(width: 128, height: 128)
    static let hiddenWidth: CGFloat = 14
    static let peekWidth: CGFloat = 62
    private static let dockThreshold: CGFloat = 18

    static func origin(_ origin: CGPoint, for size: CGSize = desktopSize, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width)),
                y: min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height)))
    }

    static func defaultOrigin(in bounds: CGRect) -> CGPoint {
        origin(CGPoint(x: bounds.maxX - desktopSize.width - 24, y: bounds.minY + 24), in: bounds)
    }

    static func edge(for proposedOrigin: CGPoint, pointer: CGPoint, in bounds: CGRect) -> PetScreenEdge? {
        if proposedOrigin.x <= bounds.minX - dockThreshold
            || (pointer.x <= bounds.minX + 6 && proposedOrigin.x < bounds.minX) { return .left }
        if proposedOrigin.x + desktopSize.width >= bounds.maxX + dockThreshold
            || (pointer.x >= bounds.maxX - 6
                && proposedOrigin.x + desktopSize.width > bounds.maxX) { return .right }
        return nil
    }

    static func dock(_ edge: PetScreenEdge, peeking: Bool, y: CGFloat, in bounds: CGRect) -> CGRect {
        let size = CGSize(width: peeking ? peekWidth : hiddenWidth, height: desktopSize.height)
        let margin = min(56, max(0, (bounds.height - size.height) / 2))
        let safe = bounds.insetBy(dx: 0, dy: margin)
        let x = edge == .left ? safe.minX : safe.maxX - size.width
        return CGRect(origin: origin(CGPoint(x: x, y: y), for: size, in: safe), size: size)
    }

    static func returnOrigin(from dock: CGRect, edge: PetScreenEdge, in bounds: CGRect) -> CGPoint {
        let inset: CGFloat = 24
        let x = edge == .left ? bounds.minX + inset : bounds.maxX - desktopSize.width - inset
        return origin(CGPoint(x: x, y: dock.minY), in: bounds)
    }
}
