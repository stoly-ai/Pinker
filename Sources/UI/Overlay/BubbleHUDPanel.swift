import AppKit

final class BubbleHUDPanel: NSPanel, NSTextViewDelegate {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private let chrome: NSView
    private let card = NSView()
    private let inputCard = NSView()
    private let input = HUDInputView(frame: .zero)
    private let replyScroll = NSScrollView()
    private let reply = NSTextField(wrappingLabelWithString: "")
    private let onSubmit: (String) -> Void
    private var localMonitor: Any?
    private var globalMonitor: Any?
    var onCancel: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let panelWidth: CGFloat = 288

    init(onSubmit: @escaping (String) -> Void) {
        self.onSubmit = onSubmit
        chrome = PetGlassChrome.make(cornerRadius: 20)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 288, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        contentView = chrome
        PetGlassChrome.embed(card, in: chrome)
        card.autoresizingMask = [.width, .height]

        inputCard.wantsLayer = true
        inputCard.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.45).cgColor
        inputCard.layer?.cornerRadius = 10
        inputCard.layer?.borderWidth = 0.5
        inputCard.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        input.setAccessibilityLabel("PixelPet 聊天输入")
        input.isRichText = false
        input.font = .systemFont(ofSize: 15)
        input.textContainerInset = NSSize(width: 4, height: 4)
        input.drawsBackground = false
        input.delegate = self

        reply.font = .systemFont(ofSize: 14)
        reply.textColor = .labelColor
        reply.drawsBackground = false
        reply.isHidden = true
        reply.maximumNumberOfLines = 0

        replyScroll.drawsBackground = false
        replyScroll.hasVerticalScroller = true
        replyScroll.autohidesScrollers = true
        replyScroll.borderType = .noBorder
        replyScroll.documentView = reply
        replyScroll.isHidden = true

        card.addSubview(inputCard)
        inputCard.addSubview(input)
        card.addSubview(replyScroll)
    }

    func present(above overlay: PetOverlayPanel, preface: String = "") {
        input.isHidden = false
        if preface.isEmpty {
            reply.stringValue = ""
            reply.isHidden = true
            replyScroll.isHidden = true
        } else {
            reply.stringValue = preface
            reply.isHidden = false
            replyScroll.isHidden = false
        }
        layoutContent(above: overlay)
        armDismissMonitors()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
    }

    func presentReply(above overlay: PetOverlayPanel) {
        input.isHidden = false
        let hidden = reply.stringValue.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
        layoutContent(above: overlay)
        armDismissMonitors()
        orderFrontRegardless()
        makeFirstResponder(input)
    }

    func setReply(_ text: String) {
        reply.stringValue = text
        let hidden = text.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return true }
            textView.string = ""
            onSubmit(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            dismiss()
            return true
        default:
            return false
        }
    }

    func dismiss() {
        removeDismissMonitors()
        input.unmarkText()
        input.string = ""
        reply.stringValue = ""
        reply.isHidden = true
        replyScroll.isHidden = true
        orderOut(nil)
        onDismiss?()
    }

    func handleOutsideClickForTests() {
        dismissFromOutside()
    }

    var inputForTests: NSTextView { input }
    var usesSystemGlassForTests: Bool { PetGlassChrome.isSystemGlass(chrome) }
    var chromeLabelsForTests: [String] {
        labels(in: chrome)
    }
    var hasCloseButtonForTests: Bool { containsButton(titled: "关闭", in: chrome) }

    private func labels(in view: NSView) -> [String] {
        let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
        return own + view.subviews.flatMap { labels(in: $0) }
    }

    private func containsButton(titled title: String, in view: NSView) -> Bool {
        if let button = view as? NSButton, button.title == title { return true }
        return view.subviews.contains { containsButton(titled: title, in: $0) }
    }

    private func dismissFromOutside() {
        guard isVisible else { return }
        onCancel?()
        dismiss()
    }

    private func armDismissMonitors() {
        removeDismissMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if self.containsEvent(event) { return event }
            self.dismissFromOutside()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            self?.dismissFromOutside()
        }
    }

    private func removeDismissMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    private func containsEvent(_ event: NSEvent) -> Bool {
        if event.window === self { return true }
        let screenPoint: NSPoint
        if let window = event.window {
            screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        } else {
            screenPoint = NSEvent.mouseLocation
        }
        return frame.contains(screenPoint)
    }

    private func layoutContent(above overlay: PetOverlayPanel?) {
        let pad: CGFloat = 14
        let inputHeight: CGFloat = 36
        let contentWidth = panelWidth - pad * 2
        var replyHeight: CGFloat = 0
        var replyContentHeight: CGFloat = 0
        if !reply.isHidden {
            let bounds = NSRect(x: 0, y: 0, width: contentWidth, height: 10_000)
            replyContentHeight = max(20, reply.cell?.cellSize(forBounds: bounds).height ?? 20)
            replyHeight = min(180, replyContentHeight)
        }
        let gap: CGFloat = replyHeight > 0 ? 10 : 0
        let height = pad + replyHeight + gap + inputHeight + pad

        var y = pad
        inputCard.frame = NSRect(x: pad, y: y, width: contentWidth, height: inputHeight)
        input.frame = NSRect(x: 8, y: 4, width: inputCard.frame.width - 16, height: inputHeight - 8)

        if !reply.isHidden {
            y += inputHeight + gap
            reply.frame = NSRect(x: 0, y: 0, width: contentWidth, height: replyContentHeight)
            replyScroll.frame = NSRect(x: pad, y: y, width: contentWidth, height: replyHeight)
            reply.scrollToVisible(NSRect(x: 0, y: replyContentHeight - 1, width: 1, height: 1))
        }

        place(above: overlay, height: height)
    }

    private func place(above overlay: PetOverlayPanel?, height: CGFloat) {
        var frame = frame
        frame.size = NSSize(width: panelWidth, height: height)
        setFrame(frame, display: true)
        chrome.frame = NSRect(origin: .zero, size: frame.size)
        card.frame = chrome.bounds
        if let overlay, overlay.isVisible, let screen = overlay.screen {
            let bounds = screen.visibleFrame
            let origin = PetWindowGeometry.bubbleOrigin(
                size: NSSize(width: panelWidth, height: height),
                pet: overlay.frame,
                headHeight: overlay.spriteHeadHeight,
                in: bounds
            )
            setFrameOrigin(origin)
        } else {
            center()
        }
    }
}

private final class HUDInputView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
