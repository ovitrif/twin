import AppKit

/// Glass Capture Settings popover opened from the bar's `•••` button:
/// toggles for touches & window frame, segmented 60/30 fps picker, and save folder.
final class CaptureSettingsPopover {
    let panel: NSPanel
    var isShown = false
    var onChange: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onChangeFolder: (() -> Void)?
    var onClose: (() -> Void)?

    private let content: NSView
    private let touchesToggle: ToggleSwitch
    private let framedToggle: ToggleSwitch
    private let fpsSegment: MiniSegment
    private let folderButton: FolderPathButton
    private let changeButton: SettingsPillButton
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private weak var anchor: NSView?
    private weak var parentWindow: NSWindow?

    private static let width: CGFloat = 296
    private static let height: CGFloat = 228

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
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

        touchesToggle = ToggleSwitch(isOn: true, label: "Show touches in recordings")
        framedToggle = ToggleSwitch(isOn: false, label: "Record window frame and shadow")
        fpsSegment = MiniSegment(options: ["60 fps", "30 fps"], selected: 0)
        folderButton = FolderPathButton()
        changeButton = SettingsPillButton(title: "Change…")

        build()
    }

    deinit {
        removeMonitors()
    }

    private func build() {
        let pad: CGFloat = 14
        let innerW = Self.width - pad * 2

        // Header
        let header = NSTextField(labelWithString: "Capture settings")
        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.frame = NSRect(x: pad, y: 12, width: 150, height: 16)
        content.addSubview(header)

        let format = NSTextField(labelWithString: "H.264 MP4")
        format.font = .systemFont(ofSize: 11.5, weight: .medium)
        format.textColor = .tertiaryLabelColor
        format.alignment = .right
        format.frame = NSRect(x: Self.width - pad - 96, y: 12, width: 96, height: 16)
        content.addSubview(format)

        func addSep(at y: CGFloat) {
            let line = NSView(frame: NSRect(x: pad, y: y, width: innerW, height: 1))
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            content.addSubview(line)
        }

        func addLabel(_ text: String, y: CGFloat) {
            let lbl = NSTextField(labelWithString: text)
            lbl.font = .systemFont(ofSize: 13, weight: .medium)
            lbl.textColor = .labelColor
            lbl.frame = NSRect(x: pad, y: y, width: 148, height: 18)
            content.addSubview(lbl)
        }

        addSep(at: 35)

        // Row 1: Show touches
        addLabel("Show touches", y: 48)
        touchesToggle.frame.origin = NSPoint(x: Self.width - pad - touchesToggle.frame.width, y: 46)
        content.addSubview(touchesToggle)

        addSep(at: 76)

        // Row 2: Window frame
        addLabel("Window frame", y: 89)
        framedToggle.frame.origin = NSPoint(x: Self.width - pad - framedToggle.frame.width, y: 87)
        content.addSubview(framedToggle)

        addSep(at: 117)

        // Row 3: Frame rate
        addLabel("Frame rate", y: 130)
        fpsSegment.frame.origin = NSPoint(x: Self.width - pad - fpsSegment.frame.width, y: 127)
        content.addSubview(fpsSegment)

        addSep(at: 158)

        // Row 4: Save to (header + Change… pill on top, full-width folder path below)
        addLabel("Save to", y: 170)
        changeButton.frame.origin = NSPoint(x: Self.width - pad - changeButton.frame.width, y: 167)
        content.addSubview(changeButton)

        folderButton.frame = NSRect(x: pad - 6, y: 194, width: innerW + 12, height: 24)
        content.addSubview(folderButton)
    }

    func sync(from settings: CaptureSettings, update: @escaping ((inout CaptureSettings) -> Void) -> Void) {
        touchesToggle.setOn(settings.showTouches, animated: false)
        framedToggle.setOn(settings.framed, animated: false)
        fpsSegment.setSelected(settings.fps == 30 ? 1 : 0, animated: false)
        folderButton.setPath(CaptureNames.short(settings.dayFolder()))

        touchesToggle.onToggle = { [weak self] on in
            update { $0.showTouches = on }
            self?.onChange?()
        }
        framedToggle.onToggle = { [weak self] on in
            update { $0.framed = on }
            self?.onChange?()
        }
        fpsSegment.onSelect = { [weak self] idx in
            update { $0.fps = idx == 1 ? 30 : 60 }
            self?.onChange?()
        }
        folderButton.onClick = { [weak self] in
            self?.dismiss()
            self?.onOpenFolder?()
        }
        changeButton.onClick = { [weak self] in
            self?.dismiss()
            self?.onChangeFolder?()
        }
    }

    func show(near button: NSView, in barPanel: NSPanel, parent: NSWindow) {
        anchor = button
        parentWindow = parent
        isShown = true

        let barFrame = barPanel.frame
        let btnInScreen = barPanel.convertToScreen(button.convert(button.bounds, to: nil))
        var x = btnInScreen.maxX - Self.width
        // Prefer above the capture bar so it mirrors the web layout; drop below if near screen top
        var y = barFrame.maxY + 8
        if let visible = (barPanel.screen ?? parent.screen ?? NSScreen.main)?.visibleFrame {
            if y + Self.height > visible.maxY {
                y = barFrame.minY - 8 - Self.height
            }
            x = min(max(x, visible.minX + 6), visible.maxX - Self.width - 6)
        }
        let targetFrame = NSRect(x: x.rounded(), y: y.rounded(), width: Self.width, height: Self.height)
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
                return event // let button's own click toggle it closed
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

private final class SettingsPillButton: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var hovered = false
    private var pressed = false

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.cornerCurve = .continuous
        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .labelColor
        label.sizeToFit()
        let w = ceil(label.frame.width) + 18
        let h: CGFloat = 24
        setFrameSize(NSSize(width: w, height: h))
        label.frame = NSRect(x: 9, y: (h - label.frame.height) / 2, width: ceil(label.frame.width), height: label.frame.height)
        addSubview(label)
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
    override func mouseDown(with event: NSEvent) { pressed = true; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if inside { onClick?() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let alpha: CGFloat = pressed ? 0.24 : hovered ? 0.17 : 0.10
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}

private final class FolderPathButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.cornerCurve = .continuous
        icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 11.5, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        label.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setPath(_ path: String) {
        label.stringValue = path
        toolTip = "Open \(path) in Finder"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 6, y: (bounds.height - 14) / 2, width: 15, height: 14)
        label.frame = NSRect(x: 26, y: (bounds.height - 15) / 2, width: max(0, bounds.width - 32), height: 15)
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
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.10 : 0).cgColor
    }
}
