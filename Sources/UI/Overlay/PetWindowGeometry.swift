import CoreGraphics

enum PetWindowGeometry {
    static let desktopSize = CGSize(width: 128, height: 128)
    /// Small pixel art is scaled up into this box. Larger frames stay at native pixels.
    static let spriteFit: CGFloat = 104
    static let ground: CGFloat = 17
    /// Gap between the painted hair and a speech bubble, in points.
    static let bubbleGap: CGFloat = 16
    /// DefaultBocchi 256 frames leave empty pixels above the ahoge.
    static let visualHeadInsetRatio: CGFloat = 31.0 / 256.0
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
        let hop = BocchiLoopTable.hopLift(spriteHeight: sprite.height)
        let top = ground + sprite.height * min(max(anchorY, 0), 1) + hop
        let width = max(sprite.width, ceil(ground + sprite.height * min(max(anchorY, 0), 1)) + 8)
        let height = max(width, ceil(top) + 8)
        return CGSize(width: width.rounded(.up), height: height.rounded(.up))
    }

    /// Local height of the painted hair inside the pet window, ignoring transparent padding.
    static func spriteHeadHeight(frameWidth: Int, frameHeight: Int, anchorY: CGFloat) -> CGFloat {
        let sprite = spriteSize(frameWidth: frameWidth, frameHeight: frameHeight)
        let canvasTop = ground + sprite.height * min(max(anchorY, 0), 1)
        return canvasTop - sprite.height * visualHeadInsetRatio
    }

    /// Hit box for petting, covering the painted head rather than hop padding above the sprite.
    static func spriteHeadHitbox(in bounds: CGRect, frameWidth: Int, frameHeight: Int,
                                 anchorY: CGFloat) -> CGRect {
        let sprite = spriteSize(frameWidth: frameWidth, frameHeight: frameHeight)
        let hair = spriteHeadHeight(frameWidth: frameWidth, frameHeight: frameHeight, anchorY: anchorY)
        let height = max(sprite.height * 0.42, 48)
        let width = max(sprite.width * 0.78, 48)
        let x = bounds.midX - width / 2
        let y = min(max(hair - height, bounds.minY), bounds.maxY - 8)
        return CGRect(x: x, y: y, width: width, height: min(height + 10, bounds.maxY - y))
    }

    static func bubbleOrigin(size: CGSize, pet: CGRect, headHeight: CGFloat, in bounds: CGRect) -> CGPoint {
        let x = min(max(pet.midX - size.width / 2, bounds.minX + 4),
                    max(bounds.minX + 4, bounds.maxX - size.width - 4))
        let above = pet.minY + headHeight + bubbleGap
        if above + size.height <= bounds.maxY - 4 {
            return CGPoint(x: x, y: above)
        }
        return CGPoint(x: x, y: pet.minY - size.height - bubbleGap)
    }

    static func origin(_ origin: CGPoint, for size: CGSize = desktopSize, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width)),
                y: min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height)))
    }

    static func defaultOrigin(in bounds: CGRect, window: CGSize = desktopSize) -> CGPoint {
        origin(CGPoint(x: bounds.maxX - window.width - 24, y: bounds.minY + 24), for: window, in: bounds)
    }
}
