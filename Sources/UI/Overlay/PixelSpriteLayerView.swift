import AppKit
import QuartzCore

final class PixelSpriteLayerView: NSView {
    enum Placement: Equatable {
        case desktop
        case edge(PetScreenEdge, peeking: Bool)
    }

    private let sprite = CALayer()
    private var pack: PetPack?
    private var frames: [Int: CGImage] = [:]
    private var selection: (clip: PetClip, flipped: Bool)?
    private var prefix: [Int] = []
    private var index = 0
    private var displayedFrame: Int?
    private var playback: Task<Void, Never>?
    private var wantsPlayback = false
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var placement = Placement.desktop

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        sprite.magnificationFilter = .nearest
        sprite.minificationFilter = .nearest
        sprite.contentsGravity = .resize
        layer?.addSublayer(sprite)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    func install(_ pack: PetPack) {
        self.pack = pack
        frames.removeAll()
        displayedFrame = nil
        selection = nil
        setAccessibilityLabel(pack.name)
        play(.idle)
    }

    func play(_ action: PetAction, facingRight: Bool = false,
              reaction: PetStandardAction? = nil, immediate: Bool = false,
              placement: Placement = .desktop) {
        guard let pack else { return }
        let next = pack.clip(action, facingRight: facingRight, reaction: reaction)
        let changed = selection?.clip != next.clip || selection?.flipped != next.flipped
            || self.placement != placement
        guard changed else { return }
        prefix = (immediate ? [] : selection?.clip.end ?? []) + next.clip.start
        selection = next
        self.placement = placement
        index = 0
        // A static frame must show the new pose immediately, including in Reduce Motion.
        display(reduceMotion || !wantsPlayback ? next.clip.loop.first
                : prefix.first ?? next.clip.loop.first)
        positionSprite()
    }

    func setPlaying(_ playing: Bool) {
        wantsPlayback = playing
        reconcilePlayback()
    }

    func setReduceMotion(_ reduce: Bool) {
        guard reduce != reduceMotion else { return }
        reduceMotion = reduce
        if reduce { display(selection?.clip.loop.first) }
        reconcilePlayback()
    }

    override func layout() {
        super.layout()
        positionSprite()
    }

    private func reconcilePlayback() {
        let playing = wantsPlayback && !reduceMotion
        guard playing else {
            playback?.cancel()
            playback = nil
            return
        }
        guard playback == nil else { return }
        if index == 0, let first = prefix.first { display(first) }
        playback = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval = self?.selection?.clip.frameDuration ?? .milliseconds(140)
                do { try await Task.sleep(for: interval) }
                catch { return }
                self?.step()
            }
        }
    }

    private func step() {
        guard let loop = selection?.clip.loop, !loop.isEmpty else { return }
        index += 1
        if index < prefix.count {
            display(prefix[index])
        } else {
            let loopIndex = (index - prefix.count) % loop.count
            display(loop[loopIndex])
            if loopIndex == 0 {
                prefix = []
                index = 0
            }
        }
    }

    private func display(_ frame: Int?) {
        guard let frame, frame != displayedFrame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if frames[frame] == nil { frames[frame] = pack?.frame(frame) }
        sprite.contents = frames[frame]
        displayedFrame = frame
        CATransaction.commit()
    }

    private func positionSprite() {
        guard let pack else { return }
        let scale = min(104 / CGFloat(pack.frameWidth), 104 / CGFloat(pack.frameHeight))
        let pixelScale = scale >= 1 ? floor(scale) : scale
        let size = CGSize(width: CGFloat(pack.frameWidth) * pixelScale,
                          height: CGFloat(pack.frameHeight) * pixelScale)
        let flipped = selection?.flipped == true
        let anchorX = flipped ? 1 - pack.anchor.x : pack.anchor.x
        let centerX: CGFloat
        switch placement {
        case .desktop:
            centerX = bounds.midX + size.width * (0.5 - anchorX)
        case .edge(.left, let peeking):
            centerX = peeking ? bounds.width - size.width * 0.43 : -size.width * 0.13
        case .edge(.right, let peeking):
            centerX = peeking ? size.width * 0.43 : bounds.width + size.width * 0.13
        }
        let ground = CGFloat(17)
        let centerY = ground + size.height * (pack.anchor.y - 0.5)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.bounds = CGRect(origin: .zero, size: size)
        sprite.position = CGPoint(x: centerX.rounded(), y: centerY.rounded())
        sprite.setAffineTransform(CGAffineTransform(scaleX: flipped ? -1 : 1, y: 1))
        CATransaction.commit()
    }

    deinit { playback?.cancel() }
}
