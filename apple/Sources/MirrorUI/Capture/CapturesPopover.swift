import AppKit

/// Glass Recent Captures popover opened from the bar's `Captures` button:
/// each row supports dragging the thumbnail straight into PRs or Slack,
/// plus Show, Copy, and in-place Trim for recordings.
final class CapturesPopover {
    let panel: NSPanel
    var isShown = false
    var onOpenFolder: (() -> Void)?
    var onAllowFolderAccess: (() -> Void)?
    var onTrim: ((URL) -> Void)?
    var onClose: (() -> Void)?

    private let content: NSView
    private let headerCount = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let listView = FlippedView()
    private let emptyLabel = NSTextField(labelWithString: "No captures yet")
    private let allowButton = RowActionButton(symbol: "lock.open", title: "Allow Downloads access")
    private let footerSep = NSView()
    private let footerButton = CapturesFooterButton()

    private var localMonitor: Any?
    private var globalMonitor: Any?
    private weak var anchor: NSView?
    private weak var parentWindow: NSWindow?

    private static let width: CGFloat = 356
    private static let headerHeight: CGFloat = 36
    private static let footerHeight: CGFloat = 38
    private static let rowHeight: CGFloat = 68
    private static let rowGap: CGFloat = 2
    private static let maxVisibleRows = 5

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 180),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.alphaValue = 0

        let glass = makeGlass(cornerRadius: 14)
        content = glass.content
        let root = NSView(frame: panel.contentLayoutRect)
        root.wantsLayer = true
        glass.container.frame = root.bounds
        glass.container.autoresizingMask = [.width, .height]
        root.addSubview(glass.container)
        panel.contentView = root
        content.frame = root.bounds
        content.autoresizingMask = [.width, .height]

        build()
    }

    deinit {
        removeMonitors()
    }

    private func build() {
        let pad: CGFloat = 14

        let title = NSTextField(labelWithString: "Recent captures")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.frame = NSRect(x: pad, y: 11, width: 170, height: 16)
        content.addSubview(title)

        headerCount.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        headerCount.textColor = .tertiaryLabelColor
        headerCount.alignment = .right
        headerCount.frame = NSRect(x: Self.width - pad - 100, y: 11, width: 100, height: 16)
        content.addSubview(headerCount)

        let topSep = NSView(frame: NSRect(x: pad, y: Self.headerHeight - 1, width: Self.width - pad * 2, height: 1))
        topSep.wantsLayer = true
        topSep.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        content.addSubview(topSep)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = listView
        content.addSubview(scroll)

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        content.addSubview(emptyLabel)

        allowButton.isHidden = true
        allowButton.onClick = { [weak self] in
            self?.dismiss()
            self?.onAllowFolderAccess?()
        }
        content.addSubview(allowButton)

        footerSep.wantsLayer = true
        footerSep.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        content.addSubview(footerSep)

        footerButton.onClick = { [weak self] in
            self?.dismiss()
            self?.onOpenFolder?()
        }
        content.addSubview(footerButton)
    }

    func show(recent urls: [URL], folder: URL, permissionDenied: Bool = false, near button: NSView, in barPanel: NSPanel, parent: NSWindow) {
        anchor = button
        parentWindow = parent
        isShown = true

        headerCount.stringValue = urls.isEmpty ? "" : "\(urls.count) \(urls.count == 1 ? "file" : "files")"
        footerButton.setFolder(CaptureNames.short(folder))

        listView.subviews.forEach { $0.removeFromSuperview() }

        let listPad: CGFloat = 6
        let innerW = Self.width - listPad * 2
        let visibleCount = min(urls.count, Self.maxVisibleRows)
        let bodyHeight: CGFloat
        if permissionDenied {
            emptyLabel.stringValue = "Downloads folder access is off for Twin Mirror"
            emptyLabel.isHidden = false
            allowButton.isHidden = false
            scroll.isHidden = true
            bodyHeight = 88
            emptyLabel.frame = NSRect(x: 16, y: Self.headerHeight + 16, width: Self.width - 32, height: 18)
            allowButton.frame.origin = NSPoint(x: ((Self.width - allowButton.frame.width) / 2).rounded(), y: Self.headerHeight + 44)
        } else if urls.isEmpty {
            emptyLabel.stringValue = "No captures yet"
            emptyLabel.isHidden = false
            allowButton.isHidden = true
            scroll.isHidden = true
            bodyHeight = 64
            emptyLabel.frame = NSRect(x: 16, y: Self.headerHeight + 22, width: Self.width - 32, height: 20)
        } else {
            emptyLabel.isHidden = true
            allowButton.isHidden = true
            scroll.isHidden = false
            var y: CGFloat = listPad
            for url in urls {
                let row = CaptureRecentRow(url: url, width: innerW, height: Self.rowHeight)
                row.frame.origin = NSPoint(x: listPad, y: y)
                row.onShow = {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                row.onCopy = {
                    Self.copyToPasteboard(url)
                }
                row.onTrim = { [weak self] in
                    self?.dismiss()
                    self?.onTrim?(url)
                }
                row.onOpen = {
                    NSWorkspace.shared.open(url)
                }
                listView.addSubview(row)
                y += Self.rowHeight + Self.rowGap
            }
            let totalListHeight = y - Self.rowGap + listPad
            bodyHeight = min(totalListHeight, CGFloat(visibleCount) * (Self.rowHeight + Self.rowGap) - Self.rowGap + listPad * 2)
            listView.frame = NSRect(x: 0, y: 0, width: Self.width, height: totalListHeight)
            scroll.frame = NSRect(x: 0, y: Self.headerHeight, width: Self.width, height: bodyHeight)
            listView.scroll(.zero)
        }

        let totalHeight = Self.headerHeight + bodyHeight + Self.footerHeight
        let pad: CGFloat = 14
        footerSep.frame = NSRect(x: pad, y: Self.headerHeight + bodyHeight, width: Self.width - pad * 2, height: 1)
        footerButton.frame = NSRect(x: 6, y: Self.headerHeight + bodyHeight + 4, width: Self.width - 12, height: Self.footerHeight - 8)

        let barFrame = barPanel.frame
        let btnInScreen = barPanel.convertToScreen(button.convert(button.bounds, to: nil))
        var x = btnInScreen.maxX - Self.width
        var y = barFrame.maxY + 8
        if let visible = (barPanel.screen ?? parent.screen ?? NSScreen.main)?.visibleFrame {
            if y + totalHeight > visible.maxY {
                y = barFrame.minY - 8 - totalHeight
            }
            x = min(max(x, visible.minX + 6), visible.maxX - Self.width - 6)
        }
        let targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: Self.width, height: totalHeight)
        panel.setFrame(targetFrame.offsetBy(dx: 0, dy: -6), display: false)
        panel.level = parent.level
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(targetFrame, display: true)
        }
        installMonitors()
    }

    func dismiss() {
        guard isShown else { return }
        isShown = false
        removeMonitors()
        onClose?()
        let endFrame = panel.frame.offsetBy(dx: 0, dy: -4)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(endFrame, display: true)
        }, completionHandler: { [weak self] in
            guard let self, !self.isShown else { return }
            self.parentWindow?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
        })
    }

    static func copyToPasteboard(_ url: URL) {
        let board = NSPasteboard.general
        board.clearContents()
        var objects: [NSPasteboardWriting] = [url as NSURL]
        if url.pathExtension.lowercased() == "png", let image = NSImage(contentsOf: url) {
            objects.append(image)
        }
        board.writeObjects(objects)
    }

    private func installMonitors() {
        removeMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.isShown else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { // Escape
                    self.dismiss()
                    return nil
                }
                return event
            }
            let screenPt = NSEvent.mouseLocation
            if self.panel.frame.contains(screenPt) { return event }
            if let anchor = self.anchor, let win = anchor.window,
               win.convertToScreen(anchor.convert(anchor.bounds, to: nil)).contains(screenPt) {
                return event
            }
            self.dismiss()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isShown else { return }
            if !self.panel.frame.contains(NSEvent.mouseLocation) {
                self.dismiss()
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
    }
}

private final class CaptureRecentRow: NSView {
    var onShow: (() -> Void)?
    var onCopy: (() -> Void)?
    var onTrim: (() -> Void)?
    var onOpen: (() -> Void)?

    private let url: URL
    private let thumb = DragThumbnail()
    private let title = NSTextField(labelWithString: "")
    private let kindBadge = NSTextField(labelWithString: "")
    private let showBtn = RowActionButton(symbol: "folder", title: "Show")
    private let copyBtn = RowActionButton(symbol: "doc.on.doc", title: "Copy")
    private let trimBtn = RowActionButton(symbol: "scissors", title: "Trim")
    private var hovered = false

    init(url: URL, width: CGFloat, height: CGFloat) {
        self.url = url
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous

        let isVideo = url.pathExtension.lowercased() == "mp4"
        thumb.url = url
        thumb.image = CaptureThumbnails.shared.image(for: url, size: 104)
        thumb.frame = NSRect(x: 8, y: 8, width: 52, height: height - 16)
        addSubview(thumb)

        let left: CGFloat = 70
        let rightPad: CGFloat = 8

        kindBadge.stringValue = isVideo ? "MP4" : "PNG"
        kindBadge.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        kindBadge.textColor = .tertiaryLabelColor
        kindBadge.alignment = .right
        kindBadge.sizeToFit()
        kindBadge.frame = NSRect(x: width - rightPad - kindBadge.frame.width, y: 11, width: kindBadge.frame.width, height: 14)
        addSubview(kindBadge)

        title.stringValue = url.deletingPathExtension().lastPathComponent
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingMiddle
        title.frame = NSRect(x: left, y: 10, width: max(40, kindBadge.frame.minX - left - 8), height: 16)
        title.toolTip = CaptureNames.short(url)
        addSubview(title)

        showBtn.onClick = { [weak self] in self?.onShow?() }
        copyBtn.onClick = { [weak self] in
            self?.onCopy?()
            self?.copyBtn.flashTitle("Copied")
        }
        trimBtn.onClick = { [weak self] in self?.onTrim?() }
        trimBtn.isHidden = !isVideo

        var x = left
        for button in [showBtn, copyBtn, trimBtn] where !button.isHidden {
            button.frame.origin = NSPoint(x: x, y: height - 32)
            addSubview(button)
            x += button.frame.width + 6
        }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt), !thumb.frame.contains(pt) else { return }
        // Clicking the filename/background opens the capture
        if !showBtn.frame.contains(pt) && !copyBtn.frame.contains(pt) && (trimBtn.isHidden || !trimBtn.frame.contains(pt)) {
            onOpen?()
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.07 : 0).cgColor
    }
}

private final class RowActionButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let defaultTitle: String
    private var hovered = false
    private var pressed = false
    private var resetWork: DispatchWorkItem?

    init(symbol: String, title: String) {
        self.defaultTitle = title
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 24))
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.cornerCurve = .continuous
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        icon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        icon.contentTintColor = .labelColor
        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .labelColor
        addSubview(icon)
        addSubview(label)
        sizeToFitContent()
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func flashTitle(_ temporary: String) {
        resetWork?.cancel()
        label.stringValue = temporary
        sizeToFitContent()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.label.stringValue = self.defaultTitle
            self.sizeToFitContent()
        }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func sizeToFitContent() {
        label.sizeToFit()
        icon.frame = NSRect(x: 7, y: 5, width: 14, height: 14)
        label.frame = NSRect(x: 24, y: 4.5, width: label.frame.width, height: 15)
        setFrameSize(NSSize(width: label.frame.maxX + 8, height: 24))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { pressed = true; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if inside { onClick?() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let alpha: CGFloat = pressed ? 0.24 : hovered ? 0.16 : 0.08
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}

private final class CapturesFooterButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Show All in Finder")
    private let folderLabel = NSTextField(labelWithString: "")
    private var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        folderLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        folderLabel.textColor = .tertiaryLabelColor
        folderLabel.alignment = .right
        folderLabel.lineBreakMode = .byTruncatingMiddle
        for view in [icon, titleLabel, folderLabel] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setFolder(_ text: String) {
        folderLabel.stringValue = text
        needsLayout = true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        titleLabel.sizeToFit()
        titleLabel.frame = NSRect(x: 30, y: (bounds.height - titleLabel.frame.height) / 2, width: titleLabel.frame.width, height: titleLabel.frame.height)
        let fx = titleLabel.frame.maxX + 10
        folderLabel.frame = NSRect(x: fx, y: (bounds.height - 14) / 2, width: max(0, bounds.width - fx - 8), height: 14)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.09 : 0).cgColor
    }
}
