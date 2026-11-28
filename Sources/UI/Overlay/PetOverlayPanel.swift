import AppKit

final class PetOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 128, height: 128),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        sharingType = .readOnly
        isMovableByWindowBackground = true

        let icon = NSImageView(frame: NSRect(x: 26, y: 26, width: 76, height: 76))
        icon.image = NSImage(systemSymbolName: "pawprint.circle.fill", accessibilityDescription: "PixelPet")
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .systemOrange
        contentView?.addSubview(icon)

        if let frame = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: frame.maxX - 152, y: frame.minY + 24))
        }
    }

    // On newer macOS versions, a window set to .none can reject a later .readOnly write.
    func applyingCaptureExclusion(_ enabled: Bool) -> PetOverlayPanel {
        let requested: SharingType = enabled ? .none : .readOnly
        sharingType = requested
        guard sharingType != requested else { return self }

        let replacement = PetOverlayPanel()
        replacement.sharingType = requested
        replacement.setFrameOrigin(frame.origin)
        if isVisible {
            orderOut(nil)
            replacement.orderFrontRegardless()
        }
        return replacement
    }
}
