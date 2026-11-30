import AppKit
import QuartzCore

final class PixelSpriteLayerView: NSView {
    private let sprite = CALayer()
    private var pack: PetPack?
    private var frames: [Int: CGImage] = [:]
    private var selection: (clip: PetClip, flipped: Bool)?
    private var sequencer: PetClipSequencer?
    private var poseKey: String?
    private var poseIdentity: String?
    private var playingStateName: String?
    private var displayedFrame: Int?
    private var playback: Task<Void, Never>?
    private var playbackTimer: Timer?
    private var loopDeadline: Task<Void, Never>?
    private var playbackOptions = PetClipPlaybackOptions(loopMode: .forever, timedLoopSeconds: nil)
    private var consumedOutro = false
    private var reportedFinish = false
    var onClipFinished: ((String?) -> Void)?
    private var wantsPlayback = false
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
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
        sequencer = nil
        poseKey = nil
        poseIdentity = nil
        playingStateName = nil
        consumedOutro = false
        loopDeadline?.cancel()
        loopDeadline = nil
        setAccessibilityLabel(pack.name)
        play(.idle)
    }

    func play(_ action: PetAction, facingRight: Bool = false,
              reaction: PetStandardAction? = nil, stateName: String? = nil, immediate: Bool = false,
              playback override: PetClipPlaybackOptions? = nil) {
        guard let pack else { return }
        let next = pack.clip(action, facingRight: facingRight, reaction: reaction, stateName: stateName)
        let resolvedName = stateName ?? action.rawValue
        let options = override ?? PetClipPlaybackOptions.forState(resolvedName, companionSustain: false, restPeriod: false)
        let identity = "\(resolvedName)|\(next.flipped)"
        let key = "\(identity)|\(options.loopMode)|\(options.timedLoopSeconds.map { String($0) } ?? "nil")"
        if poseKey == key {
            reconcilePlayback()
            return
        }
        let samePose = poseIdentity == identity
        poseKey = key
        poseIdentity = identity
        playingStateName = resolvedName
        let previousOptions = playbackOptions
        playbackOptions = options
        loopDeadline?.cancel()
        loopDeadline = nil
        if samePose {
            if previousOptions.loopMode != options.loopMode {
                sequencer = PetClipSequencer(from: selection?.clip, to: next.clip, immediate: true, mode: options.loopMode)
                selection = next
            }
            if options.timedLoopSeconds == nil, var player = sequencer {
                player.cancelFinishAndResumeLoop()
                sequencer = player
                consumedOutro = false
                reportedFinish = false
                if let frame = player.current { display(frame) }
                reconcilePlayback()
            }
            armTimedFinish(clip: next.clip, immediate: true)
            return
        }
        let previous = consumedOutro ? selection?.clip.withoutEnd : selection?.clip
        consumedOutro = false
        reportedFinish = false
        displayedFrame = nil
        sequencer = PetClipSequencer(from: previous, to: next.clip, immediate: immediate, mode: options.loopMode)
        selection = next
        stopPlaybackClock()
        display(reduceMotion || !wantsPlayback ? next.clip.loop.first : sequencer?.current)
        positionSprite()
        reconcilePlayback()
        armTimedFinish(clip: next.clip, immediate: immediate)
    }

    func restartPlayback(immediate: Bool = false) {
        guard let clip = selection?.clip else { return }
        consumedOutro = false
        reportedFinish = false
        loopDeadline?.cancel()
        loopDeadline = nil
        sequencer = PetClipSequencer(from: nil, to: clip, immediate: immediate, mode: playbackOptions.loopMode)
        stopPlaybackClock()
        displayedFrame = nil
        display(reduceMotion || !wantsPlayback ? clip.loop.first : sequencer?.current)
        reconcilePlayback()
        armTimedFinish(clip: clip, immediate: immediate)
    }

    func finishLooping() {
        guard var player = sequencer, !player.isFinished else { return }
        player.requestFinish()
        sequencer = player
    }

    var hasTimedLoopDeadlineForTests: Bool { loopDeadline != nil }
    var playbackOptionsForTests: PetClipPlaybackOptions { playbackOptions }
    var finishRequestedForTests: Bool { sequencer?.isFinishRequested == true }
    var isLoopingForTests: Bool { sequencer?.looping == true }
    var isFinishedForTests: Bool { sequencer?.isFinished == true }
    var isFinishingForTests: Bool { sequencer?.isFinishing == true }
    var playbackRunningForTests: Bool { playback != nil || playbackTimer != nil }
    var playingStateNameForTests: String? { playingStateName }
    var currentFrameForTests: Int? { sequencer?.current }

    func advanceForTests() { step() }

    var isAdvancingGait: Bool {
        sequencer?.looping == true && sequencer?.isFinished == false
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopPlaybackClock() }
        else { reconcilePlayback() }
    }

    override func layout() {
        super.layout()
        positionSprite()
    }

    private func reconcilePlayback() {
        let playing = wantsPlayback && !reduceMotion
        guard playing else {
            stopPlaybackClock()
            return
        }
        if let current = sequencer?.current { display(current) }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            guard playback == nil else { return }
            playback = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let interval = self?.selection?.clip.frameDuration ?? .milliseconds(140)
                    do { try await Task.sleep(for: interval) }
                    catch { return }
                    self?.step()
                }
            }
            return
        }
        guard playbackTimer == nil else { return }
        playback?.cancel()
        playback = nil
        let interval = durationSeconds(selection?.clip.frameDuration ?? .milliseconds(140))
        let timer = Timer(timeInterval: max(0.016, interval), repeats: true) { [weak self] _ in
            self?.step()
        }
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
    }

    private func stopPlaybackClock() {
        playback?.cancel()
        playback = nil
        playbackTimer?.invalidate()
        playbackTimer = nil
    }

    private func step() {
        guard var player = sequencer else { return }
        display(player.advance())
        sequencer = player
        if player.isFinished, !reportedFinish {
            reportedFinish = true
            consumedOutro = true
            loopDeadline?.cancel()
            loopDeadline = nil
            onClipFinished?(playingStateName)
        }
    }

    private func armTimedFinish(clip: PetClip, immediate: Bool) {
        guard let seconds = playbackOptions.timedLoopSeconds else { return }
        let introFrames = immediate ? 0 : clip.start.count
        let intro = TimeInterval(introFrames) * durationSeconds(clip.frameDuration)
        loopDeadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(intro + seconds)) }
            catch { return }
            self?.finishLooping()
        }
    }

    private func durationSeconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1_000_000_000_000_000_000
    }

    private func display(_ frame: Int?) {
        guard let frame, frame != displayedFrame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if frames[frame] == nil { frames[frame] = pack?.frame(frame) }
        sprite.contents = frames[frame]
        displayedFrame = frame
        CATransaction.commit()
        positionSprite()
    }

    private func positionSprite() {
        guard let pack else { return }
        let size = PetWindowGeometry.spriteSize(frameWidth: pack.frameWidth, frameHeight: pack.frameHeight)
        let flipped = selection?.flipped == true
        let anchorX = flipped ? 1 - pack.anchor.x : pack.anchor.x
        let centerX = bounds.midX + size.width * (0.5 - anchorX)
        let ground = PetWindowGeometry.ground
        let hop = hopLift()
        let centerY = ground + size.height * (pack.anchor.y - 0.5) + hop
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.bounds = CGRect(origin: .zero, size: size)
        sprite.position = CGPoint(x: centerX.rounded(), y: centerY.rounded())
        sprite.setAffineTransform(CGAffineTransform(scaleX: flipped ? -1 : 1, y: 1))
        CATransaction.commit()
    }

    private func hopLift() -> CGFloat {
        guard playingStateName == "jumping",
              let clip = selection?.clip,
              let frame = displayedFrame,
              let local = clip.localFrameNumber(of: frame),
              BocchiLoopTable.hopFrames.contains(local),
              let pack else { return 0 }
        let size = PetWindowGeometry.spriteSize(frameWidth: pack.frameWidth, frameHeight: pack.frameHeight)
        return BocchiLoopTable.hopLift(spriteHeight: size.height)
    }

    func isOpaquePixel(at localPoint: NSPoint, radius: CGFloat = 2, alphaThreshold: UInt8 = 16) -> Bool {
        guard let frame = displayedFrame, let image = frames[frame] else {
            return true
        }
        let spriteFrame = sprite.frame
        guard spriteFrame.width > 0, spriteFrame.height > 0,
              spriteFrame.insetBy(dx: -radius, dy: -radius).contains(localPoint),
              image.width > 0, image.height > 0 else {
            return false
        }
        var u = (localPoint.x - spriteFrame.minX) / spriteFrame.width
        if selection?.flipped == true { u = 1 - u }
        let v = 1 - (localPoint.y - spriteFrame.minY) / spriteFrame.height
        let centerX = Int(floor(u * CGFloat(image.width)))
        let centerY = Int(floor(v * CGFloat(image.height)))
        let rx = max(0, Int(ceil(radius * CGFloat(image.width) / spriteFrame.width)))
        let ry = max(0, Int(ceil(radius * CGFloat(image.height) / spriteFrame.height)))
        let minX = max(0, centerX - rx)
        let maxX = min(image.width - 1, centerX + rx)
        let minY = max(0, centerY - ry)
        let maxY = min(image.height - 1, centerY + ry)
        guard minX <= maxX, minY <= maxY else { return false }

        let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cropped = image.cropping(to: cropRect) else { return false }
        let w = cropped.width
        let h = cropped.height
        var alphaBytes = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &alphaBytes, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else {
            return false
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return alphaBytes.contains { $0 > alphaThreshold }
    }

    deinit {
        playback?.cancel()
        loopDeadline?.cancel()
    }
}
