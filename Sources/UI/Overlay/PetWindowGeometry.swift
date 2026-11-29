import CoreGraphics

enum PetWindowGeometry {
    static let desktopSize = CGSize(width: 128, height: 128)
    static let hiddenWidth: CGFloat = 14
    static let peekWidth: CGFloat = 62
    /// Small pixel art is scaled up into this box. Larger frames stay at native pixels.
    static let spriteFit: CGFloat = 104
    static let ground: CGFloat = 17
    private static let dockThreshold: CGFloat = 18
    private static let maximumDisplay: CGFloat = 256

    static func spriteFit(frameWidth: Int, frameHeight: Int) -> CGFloat {
        let longest = CGFloat(max(frameWidth, frameHeight, 1))
        if longest <= spriteFit { return spriteFit }
        return min(longest, maximumDisplay)
    }

    static func spriteSize(frameWidth: Int, frameHeight: Int) -> CGSize {
        let longest = max(frameWidth, frameHeight, 1)
        let fit = spriteFit(frameWidth: longest, frameHeight: longest)
        let scale = min(fit / CGFloat(frameWidth), fit / CGFloat(frameHeight))
        let pixelScale = scale >= 1 ? floor(scale) : scale
        return CGSize(width: CGFloat(frameWidth) * pixelScale, height: CGFloat(frameHeight) * pixelScale)
    }

    /// Compact pets keep the 128-point window. A 256-point frame is shown at 1:1 so it is not shrunk away.
    static func windowSize(frameWidth: Int, frameHeight: Int, anchorY: CGFloat) -> CGSize {
        let sprite = spriteSize(frameWidth: frameWidth, frameHeight: frameHeight)
        if sprite.width <= spriteFit, sprite.height <= spriteFit { return desktopSize }
        let top = ground + sprite.height * min(max(anchorY, 0), 1)
        let side = max(sprite.width, ceil(top) + 8)
        return CGSize(width: side.rounded(.up), height: side.rounded(.up))
    }

    static func origin(_ origin: CGPoint, for size: CGSize = desktopSize, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width)),
                y: min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height)))
    }

    static func defaultOrigin(in bounds: CGRect, window: CGSize = desktopSize) -> CGPoint {
        origin(CGPoint(x: bounds.maxX - window.width - 24, y: bounds.minY + 24), for: window, in: bounds)
    }

    static func edge(for proposedOrigin: CGPoint, pointer: CGPoint, in bounds: CGRect,
                     window: CGSize = desktopSize) -> PetScreenEdge? {
        if proposedOrigin.x <= bounds.minX - dockThreshold
            || (pointer.x <= bounds.minX + 6 && proposedOrigin.x < bounds.minX) { return .left }
        if proposedOrigin.x + window.width >= bounds.maxX + dockThreshold
            || (pointer.x >= bounds.maxX - 6
                && proposedOrigin.x + window.width > bounds.maxX) { return .right }
        return nil
    }

    static func dock(_ edge: PetScreenEdge, peeking: Bool, y: CGFloat, in bounds: CGRect,
                     window: CGSize = desktopSize) -> CGRect {
        let scale = window.width / desktopSize.width
        let size = CGSize(width: (peeking ? peekWidth : hiddenWidth) * scale, height: window.height)
        let margin = min(56, max(0, (bounds.height - size.height) / 2))
        let safe = bounds.insetBy(dx: 0, dy: margin)
        let x = edge == .left ? safe.minX : safe.maxX - size.width
        return CGRect(origin: origin(CGPoint(x: x, y: y), for: size, in: safe), size: size)
    }

    static func returnOrigin(from dock: CGRect, edge: PetScreenEdge, in bounds: CGRect,
                             window: CGSize = desktopSize) -> CGPoint {
        let inset: CGFloat = 24
        let x = edge == .left ? bounds.minX + inset : bounds.maxX - window.width - inset
        return origin(CGPoint(x: x, y: dock.minY), for: window, in: bounds)
    }
}
