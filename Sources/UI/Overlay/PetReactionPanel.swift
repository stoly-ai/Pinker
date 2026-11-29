import AppKit

final class PetReactionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 104, height: 31),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bubble = NSView(frame: CGRect(origin: .zero, size: frame.size))
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = NSColor(srgbRed: 0.17, green: 0.13, blue: 0.19, alpha: 0.94).cgColor
        bubble.layer?.cornerRadius = 12
        label.textColor = .white
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.alignment = .center
        label.frame = CGRect(x: 6, y: 5, width: 92, height: 20)
        bubble.addSubview(label)
        contentView = bubble
    }

    func present(_ text: String, above pet: CGRect, in screen: CGRect) {
        label.stringValue = text
        let y = pet.maxY + 3 + frame.height <= screen.maxY ? pet.maxY + 3 : pet.minY - frame.height - 3
        let target = CGPoint(x: pet.midX - frame.width / 2, y: y)
        setFrameOrigin(PetWindowGeometry.origin(target, for: frame.size, in: screen))
        orderFrontRegardless()
    }
}
