import AppKit

/// 苹果风毛玻璃桌宠暂存架浮窗：支持把暂存的文件直接拖进微信、邮件、浏览器或 Finder。
final class DropShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onDropMoreFiles: (([URL]) -> Void)?
    var onRemoveItem: ((UUID) -> Void)?
    var onClearAll: (() -> Void)?

    private let chrome: NSView
    private let container = ShelfDropContainerView(frame: .zero)
    private let headerLabel = NSTextField(labelWithString: "Pinker 暂存架")
    private let dragAllChip = ShelfDragAllView(frame: .zero)
    private let clearButton = NSButton(title: "清空", target: nil, action: nil)
    private let closeButton = NSButton(title: "×", target: nil, action: nil)
    private let scrollView = NSScrollView()
    private let listView = FlippedListView(frame: .zero)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "把任意文件拖到 Pinker 身上或这里，就能随时拖进微信、邮件或文件夹。")

    private let panelWidth: CGFloat = 268
    private var currentItems: [ShelfItem] = []

    init() {
        chrome = PetGlassChrome.make(cornerRadius: 18)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 268, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        contentView = chrome
        PetGlassChrome.embed(container, in: chrome)
        container.autoresizingMask = [.width, .height]
        container.onFilesDropped = { [weak self] urls in
            self?.onDropMoreFiles?(urls)
        }

        headerLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerLabel.textColor = .labelColor

        clearButton.bezelStyle = .inline
        clearButton.isBordered = false
        clearButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        clearButton.contentTintColor = .secondaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(handleClear)

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.font = .systemFont(ofSize: 15, weight: .regular)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(handleCloseButton)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = listView

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        container.addSubview(headerLabel)
        container.addSubview(dragAllChip)
        container.addSubview(clearButton)
        container.addSubview(closeButton)
        container.addSubview(scrollView)
        container.addSubview(emptyLabel)
    }

    func present(items: [ShelfItem], near overlay: PetOverlayPanel?) {
        reload(items: items, near: overlay)
        orderFrontRegardless()
    }

    func reload(items: [ShelfItem], near overlay: PetOverlayPanel?) {
        currentItems = items
        headerLabel.stringValue = items.isEmpty ? "Pinker 暂存架" : "Pinker 暂存架 (\(items.count))"
        let validURLs = items.filter(\.exists).map(\.url)
        dragAllChip.urls = validURLs
        dragAllChip.isHidden = validURLs.count < 2
        clearButton.isHidden = items.isEmpty
        emptyLabel.isHidden = !items.isEmpty
        scrollView.isHidden = items.isEmpty

        rebuildRows(items: items)
        layoutPanel(near: overlay)
    }

    @objc private func handleClear() {
        onClearAll?()
    }

    @objc private func handleCloseButton() {
        orderOut(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }

    private func rebuildRows(items: [ShelfItem]) {
        listView.subviews.forEach { $0.removeFromSuperview() }
        let rowHeight: CGFloat = 42
        let contentWidth = panelWidth - 24
        var y: CGFloat = 0
        for item in items {
            let row = ShelfItemRowView(item: item, width: contentWidth, height: rowHeight)
            row.frame = NSRect(x: 0, y: y, width: contentWidth, height: rowHeight)
            row.onRemove = { [weak self] id in
                self?.onRemoveItem?(id)
            }
            row.onReveal = { url in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            listView.addSubview(row)
            y += rowHeight + 4
        }
        listView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: max(1, y))
    }

    private func layoutPanel(near overlay: PetOverlayPanel?) {
        let pad: CGFloat = 12
        let headerH: CGFloat = 24
        let contentWidth = panelWidth - pad * 2

        let bodyH: CGFloat
        if currentItems.isEmpty {
            bodyH = 54
        } else {
            bodyH = min(230, CGFloat(currentItems.count) * 46)
        }
        let totalH = pad + headerH + 8 + bodyH + pad

        var nextFrame = frame
        nextFrame.size = NSSize(width: panelWidth, height: totalH)
        if let overlay, overlay.isVisible, let screen = overlay.screen {
            let bounds = screen.visibleFrame
            let origin = PetWindowGeometry.bubbleOrigin(
                size: nextFrame.size,
                pet: overlay.frame,
                headHeight: overlay.spriteHeadHeight,
                in: bounds
            )
            nextFrame.origin = origin
        } else if !isVisible {
            if let bounds = NSScreen.main?.visibleFrame {
                nextFrame.origin = NSPoint(
                    x: bounds.midX - panelWidth / 2,
                    y: bounds.midY - totalH / 2
                )
            }
        }

        setFrame(nextFrame, display: true)
        chrome.frame = NSRect(origin: .zero, size: nextFrame.size)
        container.frame = chrome.bounds

        let headerY = totalH - pad - headerH
        closeButton.frame = NSRect(x: panelWidth - pad - 20, y: headerY + 2, width: 20, height: 20)
        var rightX = closeButton.frame.minX - 4
        if !clearButton.isHidden {
            clearButton.frame = NSRect(x: rightX - 32, y: headerY + 3, width: 32, height: 18)
            rightX = clearButton.frame.minX - 6
        }
        if !dragAllChip.isHidden {
            dragAllChip.frame = NSRect(x: rightX - 58, y: headerY + 2, width: 58, height: 20)
            rightX = dragAllChip.frame.minX - 6
        }
        headerLabel.frame = NSRect(x: pad, y: headerY + 3, width: max(60, rightX - pad), height: 18)

        let bodyRect = NSRect(x: pad, y: pad, width: contentWidth, height: bodyH)
        scrollView.frame = bodyRect
        emptyLabel.frame = bodyRect.insetBy(dx: 8, dy: 8)
    }
}

private final class FlippedListView: NSView {
    override var isFlipped: Bool { true }
}

private final class ShelfDropContainerView: NSView {
    var onFilesDropped: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractFileURLs(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private func extractFileURLs(from info: NSDraggingInfo) -> [URL] {
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
        ])
        return (objects as? [URL]) ?? []
    }
}

private final class ShelfDragAllView: NSView, NSDraggingSource {
    var urls: [URL] = []
    private let label = NSTextField(labelWithString: "全部拖出")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor

        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .controlAccentColor
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 2, y: 2, width: bounds.width - 4, height: 15)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !urls.isEmpty else { return }
        let items = urls.map { url -> NSDraggingItem in
            let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 28, height: 28)
            draggingItem.setDraggingFrame(NSRect(x: 0, y: 0, width: 28, height: 28), contents: icon)
            return draggingItem
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

private final class ShelfItemRowView: NSView, NSDraggingSource {
    private let item: ShelfItem
    var onRemove: ((UUID) -> Void)?
    var onReveal: ((URL) -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let revealButton = NSButton(title: "定位", target: nil, action: nil)
    private let removeButton = NSButton(title: "×", target: nil, action: nil)
    private var mouseDownPoint: NSPoint?

    init(item: ShelfItem, width: CGFloat, height: CGFloat) {
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.35).cgColor

        let icon = NSWorkspace.shared.icon(forFile: item.url.path)
        icon.size = NSSize(width: 24, height: 24)
        iconView.image = icon
        iconView.frame = NSRect(x: 8, y: 9, width: 24, height: 24)

        titleLabel.stringValue = item.fileName
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = item.exists ? .labelColor : .tertiaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.frame = NSRect(x: 38, y: 20, width: width - 98, height: 16)

        subtitleLabel.stringValue = item.exists ? "\(item.folderName) · 拖拽可取出" : "原文件已移动或删除"
        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = item.exists ? .secondaryLabelColor : .systemRed
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.frame = NSRect(x: 38, y: 5, width: width - 98, height: 14)

        revealButton.bezelStyle = .inline
        revealButton.isBordered = false
        revealButton.font = .systemFont(ofSize: 11)
        revealButton.contentTintColor = .controlAccentColor
        revealButton.target = self
        revealButton.action = #selector(handleReveal)
        revealButton.isHidden = !item.exists
        revealButton.frame = NSRect(x: width - 56, y: 12, width: 32, height: 18)

        removeButton.bezelStyle = .inline
        removeButton.isBordered = false
        removeButton.font = .systemFont(ofSize: 14)
        removeButton.contentTintColor = .secondaryLabelColor
        removeButton.target = self
        removeButton.action = #selector(handleRemove)
        removeButton.frame = NSRect(x: width - 22, y: 11, width: 18, height: 20)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(revealButton)
        addSubview(removeButton)
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard item.exists else { return }
        if let start = mouseDownPoint {
            let current = convert(event.locationInWindow, from: nil)
            if hypot(current.x - start.x, current.y - start.y) < 4 { return }
        }
        let draggingItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: item.url.path)
        icon.size = NSSize(width: 32, height: 32)
        draggingItem.setDraggingFrame(NSRect(x: 8, y: 5, width: 32, height: 32), contents: icon)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    @objc private func handleReveal() {
        onReveal?(item.url)
    }

    @objc private func handleRemove() {
        onRemove?(item.id)
    }
}
