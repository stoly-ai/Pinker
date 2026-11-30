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
    private let captureNoticeRow = NSView()
    private let captureNoticeLabel = NSTextField(labelWithString: "")
    private let captureUndoButton = NSButton(title: "撤销", target: nil, action: nil)
    private var captureUndoAction: (() -> Void)?
    private var captureFadeTask: Task<Void, Never>?
    private weak var lastOverlay: PetOverlayPanel?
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

        captureNoticeLabel.font = .systemFont(ofSize: 12)
        captureNoticeLabel.textColor = .secondaryLabelColor
        captureNoticeLabel.lineBreakMode = .byTruncatingTail

        captureUndoButton.bezelStyle = .inline
        captureUndoButton.isBordered = false
        captureUndoButton.font = .systemFont(ofSize: 12, weight: .medium)
        captureUndoButton.contentTintColor = .controlAccentColor
        captureUndoButton.target = self
        captureUndoButton.action = #selector(handleCaptureUndo)

        captureNoticeRow.isHidden = true
        captureNoticeRow.addSubview(captureNoticeLabel)
        captureNoticeRow.addSubview(captureUndoButton)
        card.addSubview(captureNoticeRow)
    }

    func present(above overlay: PetOverlayPanel, preface: String = "") {
        lastOverlay = overlay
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
        overlay.keepAnimating()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
        overlay.keepAnimating()
    }

    func presentReply(above overlay: PetOverlayPanel) {
        lastOverlay = overlay
        input.isHidden = false
        let hidden = reply.stringValue.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
        layoutContent(above: overlay)
        armDismissMonitors()
        overlay.keepAnimating()
        orderFrontRegardless()
        makeFirstResponder(input)
        overlay.keepAnimating()
    }

    func setReply(_ text: String) {
        reply.stringValue = text
        let hidden = text.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
    }

    func showCaptureNotice(_ text: String, autoDismissAfter seconds: TimeInterval = 5, onUndo: (() -> Void)?) {
        captureFadeTask?.cancel()
        captureNoticeLabel.stringValue = text
        captureUndoAction = onUndo
        captureUndoButton.isHidden = (onUndo == nil)
        captureNoticeRow.alphaValue = 1
        captureNoticeRow.isHidden = false
        layoutContent(above: lastOverlay)

        guard seconds > 0 else { return }
        captureFadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            self.hideCaptureNotice()
        }
    }

    func hideCaptureNotice() {
        captureFadeTask?.cancel()
        captureFadeTask = nil
        captureUndoAction = nil
        guard !captureNoticeRow.isHidden else { return }
        captureNoticeRow.isHidden = true
        captureNoticeLabel.stringValue = ""
        layoutContent(above: lastOverlay)
    }

    @objc private func handleCaptureUndo() {
        let action = captureUndoAction
        hideCaptureNotice()
        action?()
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
        captureFadeTask?.cancel()
        captureFadeTask = nil
        captureUndoAction = nil
        captureNoticeRow.isHidden = true
        captureNoticeLabel.stringValue = ""
        orderOut(nil)
        onDismiss?()
    }

    func handleOutsideClickForTests() {
        dismissFromOutside()
    }

    func performCaptureUndoForTests() {
        handleCaptureUndo()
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
        let noticeHeight: CGFloat = captureNoticeRow.isHidden ? 0 : 20
        let noticeGap: CGFloat = noticeHeight > 0 ? 6 : 0
        let gap: CGFloat = replyHeight > 0 ? 10 : 0
        let height = pad + replyHeight + gap + noticeHeight + noticeGap + inputHeight + pad

        var y = pad
        inputCard.frame = NSRect(x: pad, y: y, width: contentWidth, height: inputHeight)
        input.frame = NSRect(x: 8, y: 4, width: inputCard.frame.width - 16, height: inputHeight - 8)
        y += inputHeight

        if !captureNoticeRow.isHidden {
            y += noticeGap
            captureNoticeRow.frame = NSRect(x: pad, y: y, width: contentWidth, height: noticeHeight)
            let undoWidth: CGFloat = 36
            captureNoticeLabel.frame = NSRect(x: 0, y: 2, width: contentWidth - undoWidth - 6, height: 16)
            captureUndoButton.frame = NSRect(x: contentWidth - undoWidth, y: 0, width: undoWidth, height: 20)
            y += noticeHeight
        }

        if !reply.isHidden {
            y += gap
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
