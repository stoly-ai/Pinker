import AppKit

final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class BubbleHUDPanel: NSPanel, NSTextViewDelegate {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private let input = HUDInputView(frame: NSRect(x: 12, y: 12, width: 276, height: 34))
    private let instructions = NSTextField(labelWithString: "中文输入法验证 · Return 提交 · Esc 关闭")
    private let reply = NSTextField(wrappingLabelWithString: "")
    private let cancel = FirstMouseButton(title: "停止", target: nil, action: nil)
    private let onSubmit: (String) -> Void
    var onCancel: (() -> Void)?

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
        instructions.frame = NSRect(x: 12, y: 54, width: 336, height: 18)
        instructions.textColor = .secondaryLabelColor
        input.setAccessibilityLabel("PixelPet 快捷输入")
        input.isRichText = false
        input.font = .systemFont(ofSize: 16)
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.delegate = self
        reply.frame = NSRect(x: 12, y: 54, width: 270, height: 18)
        reply.isHidden = true
        reply.maximumNumberOfLines = 6
        cancel.frame = NSRect(x: 292, y: 50, width: 56, height: 24)
        cancel.target = self
        cancel.action = #selector(cancelClicked)
        cancel.isHidden = true
        contentView?.addSubview(instructions)
        contentView?.addSubview(reply)
        contentView?.addSubview(cancel)
        contentView?.addSubview(input)
    }

    func present(above overlay: PetOverlayPanel, preface: String = "") {
        input.isHidden = false
        instructions.isHidden = false
        instructions.stringValue = preface.isEmpty
            ? "中文输入法验证 · Return 提交 · Esc 关闭"
            : preface
        place(above: overlay, height: preface.isEmpty ? 80 : 96)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
    }

    func presentReply(above overlay: PetOverlayPanel) {
        input.isHidden = true
        instructions.isHidden = true
        reply.isHidden = false
        cancel.isHidden = false
        place(above: overlay, height: max(80, reply.frame.height + 48))
        orderFrontRegardless()
    }

    func setReply(_ text: String) {
        reply.stringValue = text
        reply.isHidden = text.isEmpty
        cancel.isHidden = text.isEmpty
        let bounds = NSRect(x: 0, y: 0, width: 270, height: 1_000)
        let height = min(120, max(18, reply.cell?.cellSize(forBounds: bounds).height ?? 18))
        reply.frame = NSRect(x: 12, y: 40, width: 270, height: height)
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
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

    @objc private func cancelClicked() {
        onCancel?()
        dismiss()
    }

    private func place(above overlay: PetOverlayPanel, height: CGFloat) {
        var frame = frame
        frame.size = NSSize(width: 360, height: height)
        setFrame(frame, display: true)
        if overlay.isVisible, let screen = overlay.screen {
            let bounds = screen.visibleFrame
            let x = max(bounds.minX, min(overlay.frame.midX - frame.width / 2, bounds.maxX - frame.width))
            let y = overlay.frame.maxY + 8
            setFrameOrigin(NSPoint(x: x, y: min(y, bounds.maxY - height)))
        } else {
            center()
        }
    }
}

private final class HUDInputView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
