import AppKit

final class BubbleHUDPanel: NSPanel, NSTextViewDelegate {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private let input = HUDInputView(frame: NSRect(x: 12, y: 12, width: 336, height: 34))
    private let onSubmit: (String) -> Void

    init(onSubmit: @escaping (String) -> Void) {
        self.onSubmit = onSubmit
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let instructions = NSTextField(labelWithString: "中文输入法验证 · Return 提交 · Esc 关闭")
        instructions.frame = NSRect(x: 12, y: 54, width: 336, height: 18)
        instructions.textColor = .secondaryLabelColor
        input.setAccessibilityLabel("PixelPet 快捷输入")
        input.isRichText = false
        input.font = .systemFont(ofSize: 16)
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.delegate = self
        contentView?.addSubview(instructions)
        contentView?.addSubview(input)
    }

    func present(above overlay: PetOverlayPanel) {
        if overlay.isVisible, let screen = overlay.screen {
            let bounds = screen.visibleFrame
            let x = max(bounds.minX, min(overlay.frame.midX - frame.width / 2, bounds.maxX - frame.width))
            let y = overlay.frame.maxY + 8
            setFrameOrigin(NSPoint(x: x, y: min(y, bounds.maxY - frame.height)))
        } else {
            center()
        }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // Let the native text system handle keys for an active IME composition.
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return true }
            dismiss()
            onSubmit(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    func dismiss() {
        input.unmarkText()
        input.string = ""
        orderOut(nil)
    }
}

private final class HUDInputView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
