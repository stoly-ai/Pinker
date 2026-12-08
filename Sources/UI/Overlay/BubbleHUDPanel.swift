import AppKit

final class BubbleHUDPanel: NSPanel, NSTextViewDelegate {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private let chrome: NSView
    private let card = NSView()
    private let borderOverlay = GlassBorderView(frame: .zero)

    private let inputCard = NSView()
    private let input = HUDInputView(frame: .zero)
    private let inputPlaceholder = NSTextField(labelWithString: "问问 Pinker，回车发送…")

    private let replyCard = NSView()
    private let replyAccentBar = NSView()
    private let replyScroll = NSScrollView()
    private let reply = NSTextField(wrappingLabelWithString: "")

    private let captureNoticeRow = NSView()
    private let captureNoticeLabel = NSTextField(labelWithString: "")
    private let captureUndoButton = NSButton(title: "撤销", target: nil, action: nil)
    private var captureUndoAction: (() -> Void)?
    private var captureFadeTask: Task<Void, Never>?

    private let pluginToolbarRow = NSView()
    private let pluginIconView = NSImageView()
    private let pluginTitleLabel = NSTextField(labelWithString: "")
    private let pluginSourceToggleButton = GlassMiniPillButton(title: "原文", symbolName: "text.quote")
    private let pluginCopyButton = GlassMiniPillButton(title: "复制", symbolName: "doc.on.doc")
    private var pluginReplyText = ""
    private var pluginSourceText: String?
    private var pluginCopyText: String?
    private var showingPluginSource = false
    private var isSelectionPromptMode = false
    private var copyResetTask: Task<Void, Never>?
    private var pluginCancelAction: (() -> Void)?
    private var isDismissing = false

    private let quickPromptsContainer = NSView()
    private var quickPromptChips: [GlassActionChip] = []
    private var quickPromptItems: [QuickPromptItem] = []
    private var quickPromptSelectAction: ((QuickPromptItem) -> Void)?
    private var customSubmitOverride: ((String) -> Void)?

    private weak var lastOverlay: PetOverlayPanel?
    private let onSubmit: (String) -> Void
    private var localMonitor: Any?
    private var globalMonitor: Any?
    var onCancel: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onPluginFollowUp: ((String) -> Void)?

    private let panelWidth: CGFloat = 254
    private let cornerRadius: CGFloat = 22

    init(onSubmit: @escaping (String) -> Void) {
        self.onSubmit = onSubmit
        chrome = PetGlassChrome.make(cornerRadius: 22)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 254, height: 74),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        contentView = chrome
        PetGlassChrome.embed(card, in: chrome)
        card.autoresizingMask = [.width, .height]

        borderOverlay.cornerRadius = cornerRadius
        borderOverlay.autoresizingMask = [.width, .height]
        card.addSubview(borderOverlay)

        // 玻璃胶囊输入框
        inputCard.wantsLayer = true
        inputCard.layer?.cornerRadius = 19
        inputCard.layer?.borderWidth = 0.75
        applyGlassSurfaceColors()

        input.setAccessibilityLabel("Pinker 聊天输入")
        input.isRichText = false
        input.font = .systemFont(ofSize: 14)
        input.textColor = .labelColor
        input.insertionPointColor = .controlAccentColor
        input.textContainerInset = NSSize(width: 4, height: 5)
        input.drawsBackground = false
        input.delegate = self

        inputPlaceholder.font = .systemFont(ofSize: 13.5)
        inputPlaceholder.textColor = .tertiaryLabelColor
        inputPlaceholder.drawsBackground = false
        inputPlaceholder.isBezeled = false
        inputPlaceholder.isEditable = false
        inputPlaceholder.isSelectable = false

        // 引用 / 回复区域
        replyCard.wantsLayer = true
        replyCard.layer?.cornerRadius = 12
        replyCard.isHidden = true

        replyAccentBar.wantsLayer = true
        replyAccentBar.layer?.cornerRadius = 1.5
        replyAccentBar.isHidden = true

        reply.font = .systemFont(ofSize: 13.5)
        reply.textColor = .labelColor
        reply.drawsBackground = false
        reply.isHidden = true
        reply.maximumNumberOfLines = 0
        reply.isSelectable = true

        replyScroll.drawsBackground = false
        replyScroll.hasVerticalScroller = true
        replyScroll.autohidesScrollers = true
        replyScroll.borderType = .noBorder
        replyScroll.documentView = reply
        replyScroll.isHidden = true

        card.addSubview(inputCard)
        inputCard.addSubview(inputPlaceholder)
        inputCard.addSubview(input)
        replyCard.addSubview(replyAccentBar)
        replyCard.addSubview(replyScroll)
        card.addSubview(replyCard)

        // 记忆捕捉轻提示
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

        // 顶部插件玻璃标题栏
        if let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Pinker") {
            let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
            pluginIconView.image = symbol.withSymbolConfiguration(config)
            pluginIconView.contentTintColor = .controlAccentColor
        }

        pluginTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        pluginTitleLabel.textColor = .labelColor
        pluginTitleLabel.lineBreakMode = .byTruncatingTail

        pluginSourceToggleButton.onClick = { [weak self] in
            self?.handleTogglePluginSource()
        }
        pluginCopyButton.onClick = { [weak self] in
            self?.handleCopyPluginText()
        }

        pluginToolbarRow.isHidden = true
        pluginToolbarRow.addSubview(pluginIconView)
        pluginToolbarRow.addSubview(pluginTitleLabel)
        pluginToolbarRow.addSubview(pluginSourceToggleButton)
        pluginToolbarRow.addSubview(pluginCopyButton)
        card.addSubview(pluginToolbarRow)

        quickPromptsContainer.isHidden = true
        card.addSubview(quickPromptsContainer)
    }

    func present(above overlay: PetOverlayPanel, preface: String = "") {
        clearPluginState()
        lastOverlay = overlay
        input.isHidden = false
        inputPlaceholder.stringValue = "和 Pinker 聊聊，回车发送…"
        updatePlaceholderVisibility()
        if preface.isEmpty {
            reply.stringValue = ""
            reply.isHidden = true
            replyScroll.isHidden = true
            replyCard.isHidden = true
        } else {
            reply.stringValue = preface
            reply.isHidden = false
            replyScroll.isHidden = false
            replyCard.isHidden = false
        }
        applyGlassSurfaceColors()
        layoutContent(above: overlay)
        armDismissMonitors()
        overlay.keepAnimating()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
        overlay.keepAnimating()
    }

    func presentReply(above overlay: PetOverlayPanel) {
        clearPluginState()
        lastOverlay = overlay
        input.isHidden = false
        inputPlaceholder.stringValue = "继续追问 Pinker…"
        updatePlaceholderVisibility()
        let hidden = reply.stringValue.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
        replyCard.isHidden = hidden
        applyGlassSurfaceColors()
        layoutContent(above: overlay)
        armDismissMonitors()
        overlay.keepAnimating()
        orderFrontRegardless()
        makeFirstResponder(input)
        overlay.keepAnimating()
    }

    func presentPluginOutput(
        above overlay: PetOverlayPanel,
        title: String,
        text: String,
        sourceText: String? = nil,
        copyText: String? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        clearPluginState()
        lastOverlay = overlay
        isSelectionPromptMode = false
        pluginTitleLabel.stringValue = title
        pluginCancelAction = onCancel
        pluginToolbarRow.isHidden = false
        input.isHidden = false
        inputPlaceholder.stringValue = "继续追问 Pinker…"
        updatePlaceholderVisibility()
        applyPluginOutput(text: text, sourceText: sourceText, copyText: copyText)
        applyGlassSurfaceColors()
        layoutContent(above: overlay)
        armDismissMonitors()
        overlay.keepAnimating()
        orderFrontRegardless()
        makeFirstResponder(input)
        overlay.keepAnimating()
    }

    func presentSelectionPrompt(
        above overlay: PetOverlayPanel,
        title: String,
        selectedText: String,
        prompts: [QuickPromptItem],
        onSelectPrompt: @escaping (QuickPromptItem) -> Void,
        onSubmitCustom: @escaping (String) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        clearPluginState()
        lastOverlay = overlay
        isSelectionPromptMode = true
        pluginTitleLabel.stringValue = title
        pluginCancelAction = onCancel
        pluginToolbarRow.isHidden = false
        input.isHidden = false
        inputPlaceholder.stringValue = "针对划选内容提问，回车发送…"
        updatePlaceholderVisibility()

        let preview = Self.compactSelectionPreview(selectedText)
        applyPluginOutput(text: preview, sourceText: selectedText, copyText: nil)

        quickPromptSelectAction = onSelectPrompt
        customSubmitOverride = onSubmitCustom
        rebuildQuickPromptChips(prompts)
        applyGlassSurfaceColors()
        layoutContent(above: overlay)
        armDismissMonitors()
        overlay.keepAnimating()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(input)
        overlay.keepAnimating()
    }

    func updateQuickPrompts(_ prompts: [QuickPromptItem]) {
        guard !quickPromptsContainer.isHidden else { return }
        rebuildQuickPromptChips(prompts)
        layoutContent(above: lastOverlay)
    }

    func updatePluginOutput(text: String, sourceText: String? = nil, copyText: String? = nil) {
        applyPluginOutput(text: text, sourceText: sourceText, copyText: copyText)
        layoutContent(above: lastOverlay)
    }

    func setReply(_ text: String) {
        reply.stringValue = text
        let hidden = text.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
        replyCard.isHidden = hidden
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

    private func handleTogglePluginSource() {
        guard pluginSourceText != nil else { return }
        showingPluginSource.toggle()
        refreshPluginReplyText()
        layoutContent(above: lastOverlay)
    }

    private func handleCopyPluginText() {
        guard let copyText = pluginCopyText, !copyText.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(copyText, forType: .string)

        copyResetTask?.cancel()
        pluginCopyButton.setTitle("已复制", symbolName: "checkmark")
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, !Task.isCancelled else { return }
            self.pluginCopyButton.setTitle("复制", symbolName: "doc.on.doc")
        }
    }

    private func handleQuickPromptSelected(at index: Int) {
        guard index >= 0, index < quickPromptItems.count else { return }
        let item = quickPromptItems[index]
        let action = quickPromptSelectAction
        clearQuickPrompts()
        action?(item)
    }

    func textDidChange(_ notification: Notification) {
        updatePlaceholderVisibility()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return true }
            textView.string = ""
            updatePlaceholderVisibility()
            handleSubmittedText(text)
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
        guard !isDismissing else { return }
        isDismissing = true
        defer { isDismissing = false }
        removeDismissMonitors()
        let cancelPlugin = pluginCancelAction
        pluginCancelAction = nil
        input.unmarkText()
        input.string = ""
        updatePlaceholderVisibility()
        reply.stringValue = ""
        reply.isHidden = true
        replyScroll.isHidden = true
        replyCard.isHidden = true
        captureFadeTask?.cancel()
        captureFadeTask = nil
        captureUndoAction = nil
        captureNoticeRow.isHidden = true
        captureNoticeLabel.stringValue = ""
        clearPluginState()
        orderOut(nil)
        cancelPlugin?()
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
    var pluginToolbarVisibleForTests: Bool { !pluginToolbarRow.isHidden }
    var displayedReplyForTests: String { reply.stringValue }
    var quickPromptTitlesForTests: [String] { quickPromptItems.map(\.title) }

    func togglePluginSourceForTests() {
        handleTogglePluginSource()
    }

    func clickQuickPromptForTests(at index: Int) {
        handleQuickPromptSelected(at: index)
    }

    func submitTypedTextForTests(_ text: String) {
        handleSubmittedText(text)
    }

    private func handleSubmittedText(_ text: String) {
        if let override = customSubmitOverride {
            clearQuickPrompts()
            override(text)
        } else if !pluginToolbarRow.isHidden, !isSelectionPromptMode, let followUp = onPluginFollowUp {
            followUp(text)
        } else {
            onSubmit(text)
        }
    }

    private func updatePlaceholderVisibility() {
        inputPlaceholder.isHidden = !input.string.isEmpty
    }

    private func applyGlassSurfaceColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        inputCard.layer?.backgroundColor = isDark
            ? NSColor.white.withAlphaComponent(0.10).cgColor
            : NSColor.white.withAlphaComponent(0.58).cgColor
        inputCard.layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.20).cgColor
            : NSColor.black.withAlphaComponent(0.10).cgColor

        if isSelectionPromptMode {
            replyCard.layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.08).cgColor
                : NSColor.black.withAlphaComponent(0.045).cgColor
            replyCard.layer?.borderWidth = 0.5
            replyCard.layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.12).cgColor
                : NSColor.black.withAlphaComponent(0.06).cgColor
            replyAccentBar.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            replyAccentBar.isHidden = false
            reply.font = .systemFont(ofSize: 13)
            reply.textColor = .secondaryLabelColor
        } else {
            replyCard.layer?.backgroundColor = NSColor.clear.cgColor
            replyCard.layer?.borderWidth = 0
            replyAccentBar.isHidden = true
            reply.font = .systemFont(ofSize: 13.5)
            reply.textColor = .labelColor
        }
    }

    private func rebuildQuickPromptChips(_ prompts: [QuickPromptItem]) {
        quickPromptChips.forEach { $0.removeFromSuperview() }
        quickPromptChips.removeAll()
        quickPromptItems = Array(prompts.prefix(3))
        quickPromptsContainer.isHidden = quickPromptItems.isEmpty

        for (index, item) in quickPromptItems.enumerated() {
            let symbolName: String
            switch item.id {
            case "translate": symbolName = "character.book.closed"
            case "explain": symbolName = "lightbulb"
            case "expand": symbolName = "sparkles"
            default: symbolName = "bubble.left"
            }
            let chip = GlassActionChip(title: item.title, symbolName: symbolName)
            chip.onClick = { [weak self] in
                self?.handleQuickPromptSelected(at: index)
            }
            quickPromptsContainer.addSubview(chip)
            quickPromptChips.append(chip)
        }
    }

    private func clearQuickPrompts() {
        quickPromptChips.forEach { $0.removeFromSuperview() }
        quickPromptChips.removeAll()
        quickPromptItems.removeAll()
        quickPromptSelectAction = nil
        customSubmitOverride = nil
        quickPromptsContainer.isHidden = true
    }

    private static func compactSelectionPreview(_ text: String) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 42 {
            return oneLine
        }
        return "\(oneLine.prefix(42))…"
    }

    private func applyPluginOutput(text: String, sourceText: String?, copyText: String?) {
        pluginReplyText = text
        pluginSourceText = sourceText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? sourceText : nil
        pluginCopyText = copyText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? copyText : nil
        pluginSourceToggleButton.isHidden = (pluginSourceText == nil)
        pluginCopyButton.isHidden = (pluginCopyText == nil)
        refreshPluginReplyText()
    }

    private func refreshPluginReplyText() {
        let combined: String
        if showingPluginSource, let source = pluginSourceText, !source.isEmpty {
            if isSelectionPromptMode {
                combined = source
            } else {
                combined = "\(pluginReplyText)\n\n— 原文 —\n\(source)"
            }
            pluginSourceToggleButton.setTitle("收起", symbolName: "chevron.up")
        } else {
            combined = pluginReplyText
            pluginSourceToggleButton.setTitle("原文", symbolName: "text.quote")
        }
        reply.stringValue = combined
        let hidden = combined.isEmpty
        reply.isHidden = hidden
        replyScroll.isHidden = hidden
        replyCard.isHidden = hidden
    }

    private func clearPluginState() {
        copyResetTask?.cancel()
        copyResetTask = nil
        pluginCancelAction = nil
        pluginReplyText = ""
        pluginSourceText = nil
        pluginCopyText = nil
        showingPluginSource = false
        isSelectionPromptMode = false
        pluginTitleLabel.stringValue = ""
        pluginCopyButton.setTitle("复制", symbolName: "doc.on.doc")
        pluginSourceToggleButton.setTitle("原文", symbolName: "text.quote")
        pluginToolbarRow.isHidden = true
        clearQuickPrompts()
    }

    private func labels(in view: NSView) -> [String] {
        if view === inputPlaceholder { return [] }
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
        let pad: CGFloat = 12
        let inputHeight: CGFloat = 36
        let contentWidth = panelWidth - pad * 2

        let quotePadX: CGFloat = isSelectionPromptMode ? 10 : 0
        let quotePadY: CGFloat = isSelectionPromptMode ? 7 : 0
        let quoteLeftInset: CGFloat = isSelectionPromptMode ? 14 : 0
        let textWidth = contentWidth - quoteLeftInset - quotePadX

        var replyScrollHeight: CGFloat = 0
        var replyContentHeight: CGFloat = 0
        var replyCardHeight: CGFloat = 0
        if !reply.isHidden {
            let bounds = NSRect(x: 0, y: 0, width: max(40, textWidth), height: 10_000)
            replyContentHeight = max(18, reply.cell?.cellSize(forBounds: bounds).height ?? 18)
            let maxH: CGFloat = isSelectionPromptMode ? (showingPluginSource ? 120 : 40) : 185
            replyScrollHeight = min(maxH, replyContentHeight)
            replyCardHeight = replyScrollHeight + quotePadY * 2
        }

        let noticeHeight: CGFloat = captureNoticeRow.isHidden ? 0 : 20
        let noticeGap: CGFloat = noticeHeight > 0 ? 6 : 0
        let promptRowHeight: CGFloat = 28
        let promptSpacing: CGFloat = 6
        let promptsHeight: CGFloat = quickPromptsContainer.isHidden ? 0 : promptRowHeight
        let promptsGap: CGFloat = promptsHeight > 0 ? 10 : 0
        let gap: CGFloat = replyCardHeight > 0 ? 10 : 0
        let pluginHeight: CGFloat = pluginToolbarRow.isHidden ? 0 : 22
        let pluginGap: CGFloat = pluginHeight > 0 ? 8 : 0
        let height = pad + pluginHeight + pluginGap + replyCardHeight + gap + promptsHeight + promptsGap + noticeHeight + noticeGap + inputHeight + pad

        var y = pad
        inputCard.frame = NSRect(x: pad, y: y, width: contentWidth, height: inputHeight)
        input.frame = NSRect(x: 12, y: 5, width: inputCard.frame.width - 24, height: inputHeight - 10)
        inputPlaceholder.frame = NSRect(x: 16, y: 10, width: inputCard.frame.width - 32, height: 18)
        y += inputHeight

        if !captureNoticeRow.isHidden {
            y += noticeGap
            captureNoticeRow.frame = NSRect(x: pad, y: y, width: contentWidth, height: noticeHeight)
            let undoWidth: CGFloat = 36
            captureNoticeLabel.frame = NSRect(x: 0, y: 2, width: contentWidth - undoWidth - 6, height: 16)
            captureUndoButton.frame = NSRect(x: contentWidth - undoWidth, y: 0, width: undoWidth, height: 20)
            y += noticeHeight
        }

        if !quickPromptsContainer.isHidden {
            y += promptsGap
            quickPromptsContainer.frame = NSRect(x: pad, y: y, width: contentWidth, height: promptsHeight)
            let count = max(1, quickPromptChips.count)
            let totalSpacing = CGFloat(max(0, count - 1)) * promptSpacing
            let chipWidth = floor((contentWidth - totalSpacing) / CGFloat(count))
            for (idx, chip) in quickPromptChips.enumerated() {
                let bx = CGFloat(idx) * (chipWidth + promptSpacing)
                let w = idx == count - 1 ? (contentWidth - bx) : chipWidth
                chip.frame = NSRect(x: bx, y: 0, width: w, height: promptRowHeight)
            }
            y += promptsHeight
        }

        if !reply.isHidden {
            y += gap
            replyCard.frame = NSRect(x: pad, y: y, width: contentWidth, height: replyCardHeight)
            if isSelectionPromptMode {
                replyAccentBar.frame = NSRect(x: 8, y: 8, width: 2.5, height: max(8, replyCardHeight - 16))
            }
            reply.frame = NSRect(x: 0, y: 0, width: max(40, textWidth), height: replyContentHeight)
            replyScroll.frame = NSRect(
                x: quoteLeftInset,
                y: quotePadY,
                width: max(40, textWidth),
                height: replyScrollHeight
            )
            reply.scrollToVisible(NSRect(x: 0, y: replyContentHeight - 1, width: 1, height: 1))
            y += replyCardHeight
        }

        if !pluginToolbarRow.isHidden {
            y += pluginGap
            pluginToolbarRow.frame = NSRect(x: pad, y: y, width: contentWidth, height: pluginHeight)
            pluginIconView.frame = NSRect(x: 0, y: 4, width: 14, height: 14)

            let copyWidth: CGFloat = pluginCopyButton.isHidden ? 0 : 54
            let sourceWidth: CGFloat = pluginSourceToggleButton.isHidden ? 0 : 54
            let buttonGap: CGFloat = (copyWidth > 0 && sourceWidth > 0) ? 6 : 0
            let rightReserved = copyWidth + sourceWidth + buttonGap

            pluginTitleLabel.frame = NSRect(
                x: 19,
                y: 3,
                width: max(40, contentWidth - 19 - rightReserved - 6),
                height: 16
            )
            var rightX = contentWidth
            if copyWidth > 0 {
                rightX -= copyWidth
                pluginCopyButton.frame = NSRect(x: rightX, y: 0, width: copyWidth, height: 22)
            }
            if sourceWidth > 0 {
                rightX -= (sourceWidth + buttonGap)
                pluginSourceToggleButton.frame = NSRect(x: rightX, y: 0, width: sourceWidth, height: 22)
            }
        }

        place(above: overlay, height: height)
    }

    private func place(above overlay: PetOverlayPanel?, height: CGFloat) {
        var frame = frame
        frame.size = NSSize(width: panelWidth, height: height)
        setFrame(frame, display: true)
        chrome.frame = NSRect(origin: .zero, size: frame.size)
        card.frame = chrome.bounds
        borderOverlay.frame = card.bounds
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

/// 玻璃外框高光描边层，增强浅色/深色壁纸下的 Liquid Glass 轮廓质感。
private final class GlassBorderView: NSView {
    var cornerRadius: CGFloat = 24 { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let strokeColor = isDark
            ? NSColor.white.withAlphaComponent(0.22)
            : NSColor.white.withAlphaComponent(0.65)
        let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: insetRect, xRadius: cornerRadius, yRadius: cornerRadius)
        path.lineWidth = 0.75
        strokeColor.setStroke()
        path.stroke()
    }
}

/// 苹果液态玻璃风格胶囊快捷按钮（带 SF Symbol 图标与悬停/按压反馈）。
private final class GlassActionChip: NSView {
    var onClick: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var hovering = false
    private var pressed = false

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.borderWidth = 0.65

        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
            iconView.image = symbol.withSymbolConfiguration(config)
            iconView.contentTintColor = .controlAccentColor
        }

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .left
        titleLabel.drawsBackground = false
        titleLabel.isBezeled = false
        titleLabel.isEditable = false
        titleLabel.isSelectable = false

        addSubview(iconView)
        addSubview(titleLabel)
        updateStyle()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    override func layout() {
        super.layout()
        let textWidth = ceil(titleLabel.intrinsicContentSize.width)
        let iconSize: CGFloat = 13
        let gap: CGFloat = 5
        let total = iconSize + gap + textWidth
        let startX = max(8, floor((bounds.width - total) / 2))
        iconView.frame = NSRect(x: startX, y: floor((bounds.height - iconSize) / 2), width: iconSize, height: iconSize)
        titleLabel.frame = NSRect(x: startX + iconSize + gap, y: floor((bounds.height - 16) / 2), width: textWidth + 2, height: 16)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        pressed = false
        updateStyle()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        updateStyle()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateStyle()
        if inside {
            onClick?()
        }
    }

    private func updateStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if pressed {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.34 : 0.22).cgColor
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        } else if hovering {
            layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.22).cgColor
                : NSColor.white.withAlphaComponent(0.82).cgColor
            layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.34).cgColor
                : NSColor.black.withAlphaComponent(0.14).cgColor
        } else {
            layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.12).cgColor
                : NSColor.white.withAlphaComponent(0.56).cgColor
            layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.22).cgColor
                : NSColor.black.withAlphaComponent(0.09).cgColor
        }
    }
}

/// 顶部栏迷你毛玻璃操作按钮（原文 / 复制）。
private final class GlassMiniPillButton: NSView {
    var onClick: (() -> Void)?

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hovering = false

    init(title: String, symbolName: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 0.5

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.drawsBackground = false
        label.isBezeled = false
        label.isEditable = false
        label.isSelectable = false

        addSubview(iconView)
        addSubview(label)
        setTitle(title, symbolName: symbolName)
        updateStyle()
    }

    required init?(coder: NSCoder) { nil }

    func setTitle(_ title: String, symbolName: String) {
        label.stringValue = title
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            iconView.image = symbol.withSymbolConfiguration(config)
            iconView.contentTintColor = .secondaryLabelColor
        }
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    override func layout() {
        super.layout()
        let textW = ceil(label.intrinsicContentSize.width)
        let iconW: CGFloat = 11
        let gap: CGFloat = 3
        let total = iconW + gap + textW
        let startX = max(5, floor((bounds.width - total) / 2))
        iconView.frame = NSRect(x: startX, y: floor((bounds.height - iconW) / 2), width: iconW, height: iconW)
        label.frame = NSRect(x: startX + iconW + gap, y: floor((bounds.height - 14) / 2), width: textW + 2, height: 14)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateStyle()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    private func updateStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if hovering {
            layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.18).cgColor
                : NSColor.white.withAlphaComponent(0.76).cgColor
            layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.28).cgColor
                : NSColor.black.withAlphaComponent(0.12).cgColor
            label.textColor = .labelColor
            iconView.contentTintColor = .labelColor
        } else {
            layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.09).cgColor
                : NSColor.white.withAlphaComponent(0.42).cgColor
            layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.15).cgColor
                : NSColor.black.withAlphaComponent(0.07).cgColor
            label.textColor = .secondaryLabelColor
            iconView.contentTintColor = .secondaryLabelColor
        }
    }
}
