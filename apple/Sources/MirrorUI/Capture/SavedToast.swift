import AppKit
import AVKit

// The saved thumbnail, like macOS's own after a screenshot: under the bar at
// its right end, with the capture's picture (drag it into a PR or Slack),
// where it went, and Show, Copy and Trim. It fades after 6 seconds unless
// the pointer is on it; Captures keeps it.

private let toastWidth: CGFloat = 340
private let toastHeight: CGFloat = 104
private let showFor: TimeInterval = 6

final class SavedToast: NSObject {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: toastWidth, height: toastHeight),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    var onClose: (() -> Void)?
    private(set) var isShown = false
    private var capture: SavedCapture?
    private let thumb = DragThumbnail()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let file = NSTextField(labelWithString: "")
    private let showButton = BarButton(symbol: "folder", title: "Show", tooltip: "Show in Finder")
    private let copyButton = BarButton(symbol: "doc.on.doc", title: "Copy", tooltip: "Copy")
    private let trimButton = BarButton(symbol: "scissors", title: "Trim", tooltip: "Trim the recording")
    private var hideTimer: Timer?
    private weak var bar: CaptureBar?
    private(set) var trim: TrimWindow?

    override init() {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        let glass = makeGlass(cornerRadius: 14)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: toastWidth, height: toastHeight))
        glass.container.frame = root.bounds
        glass.container.autoresizingMask = [.width, .height]
        root.addSubview(glass.container)
        panel.contentView = root
        let content = glass.content
        content.frame = root.bounds

        thumb.frame = NSRect(x: 10, y: 10, width: 76, height: toastHeight - 20)
        content.addSubview(thumb)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        for label in [folder, file] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
        }
        for view in [title, detail, folder, file, showButton, copyButton, trimButton] as [NSView] { content.addSubview(view) }
        for button in [showButton, copyButton, trimButton] {
            button.label.font = .systemFont(ofSize: 12, weight: .medium)
            button.icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        }
        showButton.onClick = { [weak self] in self?.reveal() }
        copyButton.onClick = { [weak self] in self?.copy() }
        trimButton.onClick = { [weak self] in self?.openTrim() }
        panel.alphaValue = 0
    }

    func show(_ capture: SavedCapture, near bar: CaptureBar?) {
        self.capture = capture
        self.bar = bar
        thumb.url = capture.url
        thumb.isSymbol = false
        thumb.image = capture.thumbnail ?? CaptureThumbnails.shared.image(for: capture.url, size: 160)
        title.stringValue = capture.kind == .recording ? "Recording saved" : "Screenshot saved"
        title.textColor = .labelColor
        detail.stringValue = capture.kind == .recording ? clock(capture.duration) : ""
        folder.stringValue = CaptureNames.short(capture.url.deletingLastPathComponent())
        file.stringValue = capture.url.lastPathComponent
        trimButton.isHidden = capture.kind != .recording
        for button in [showButton, copyButton] { button.isHidden = false }
        layout(error: false)
        present()
    }

    func showError(_ text: String, near bar: CaptureBar?) {
        self.capture = nil
        self.bar = bar
        thumb.url = nil
        thumb.isSymbol = true
        thumb.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Error")?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
        title.stringValue = "Couldn't capture"
        title.textColor = .labelColor
        detail.stringValue = ""
        folder.stringValue = text
        file.stringValue = ""
        for button in [showButton, copyButton, trimButton] { button.isHidden = true }
        layout(error: true)
        present()
    }

    private func layout(error: Bool) {
        let left: CGFloat = 98
        let width = toastWidth - left - 12
        title.sizeToFit()
        detail.sizeToFit()
        title.frame = NSRect(x: left, y: 12, width: width - detail.frame.width - 8, height: title.frame.height)
        detail.frame = NSRect(x: toastWidth - 12 - detail.frame.width, y: 13, width: detail.frame.width, height: detail.frame.height)
        folder.maximumNumberOfLines = error ? 3 : 1
        folder.lineBreakMode = error ? .byWordWrapping : .byTruncatingMiddle
        let folderHeight: CGFloat = error ? 48 : 16
        folder.frame = NSRect(x: left, y: 33, width: width, height: folderHeight)
        file.frame = NSRect(x: left, y: 50, width: width, height: 16)
        var x = left - 8
        for button in [showButton, copyButton, trimButton] where !button.isHidden {
            button.compact = false
            button.layoutContent()
            button.setFrameSize(NSSize(width: button.frame.width, height: 28))
            button.frame.origin = NSPoint(x: x, y: toastHeight - 36)
            x += button.frame.width + 2
        }
    }

    private func present() {
        guard let bar else { return }
        let parent = bar.parentWindow
        panel.setFrameOrigin(bar.toastOrigin(for: panel.frame.size))
        panel.level = parent.level
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        isShown = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        scheduleHide(after: showFor)
    }

    func reposition(near bar: CaptureBar) {
        guard isShown || panel.parent != nil else { return }
        panel.setFrameOrigin(bar.toastOrigin(for: panel.frame.size))
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            // Kept while the pointer is on it
            if self.panel.frame.contains(NSEvent.mouseLocation) { self.scheduleHide(after: 1) } else { self.dismiss() }
        }
    }

    func dismiss() {
        guard isShown else { return }
        isShown = false
        hideTimer?.invalidate()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isShown else { return }
            self.panel.parent?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
            self.onClose?()
        })
    }

    private func reveal() {
        guard let url = capture?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func copy() {
        guard let url = capture?.url else { return }
        let board = NSPasteboard.general
        board.clearContents()
        var objects: [NSPasteboardWriting] = [url as NSURL]
        if capture?.kind == .screenshot, let image = NSImage(contentsOf: url) { objects.append(image) }
        board.writeObjects(objects)
        title.stringValue = "Copied"
        scheduleHide(after: 2)
    }

    func openTrim() {
        guard let capture, capture.kind == .recording else { return }
        openTrim(url: capture.url)
    }

    func openTrim(url: URL) {
        dismiss()
        trim?.close()
        trim = TrimWindow(url: url) { [weak self] in self?.trim = nil }
    }
}

/// The capture's picture; dragging it drags the file out
final class DragThumbnail: NSImageView, NSDraggingSource {
    var url: URL?
    /// An icon in place of a picture: tinted, on no dark ground
    var isSymbol = false {
        didSet {
            layer?.backgroundColor = isSymbol ? NSColor.clear.cgColor : NSColor.black.withAlphaComponent(0.85).cgColor
            imageScaling = isSymbol ? .scaleNone : .scaleProportionallyUpOrDown
            contentTintColor = isSymbol ? .systemRed : nil
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        isEditable = false
        unregisterDraggedTypes()
        setAccessibilityLabel("Capture; drag to share")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { if url != nil { addCursorRect(bounds, cursor: .openHand) } }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if let url, event.clickCount == 2 { NSWorkspace.shared.open(url) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let url else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}

/// A window to trim a recording with AVKit's own trimming bar; OK saves the
/// trimmed video over the original
final class TrimWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let player: AVPlayerView
    private let url: URL
    private let onClose: () -> Void

    init(url: URL, onClose: @escaping () -> Void) {
        self.url = url
        self.onClose = onClose
        let asset = AVURLAsset(url: url)
        let size = asset.tracks(withMediaType: .video).first?.naturalSize ?? CGSize(width: 1080, height: 1920)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = min(screen.height * 0.7, 900)
        let width = max(480, min(screen.width * 0.8, height * size.width / max(size.height, 1)))
        window = NSWindow(contentRect: NSRect(x: screen.midX - width / 2, y: screen.midY - height / 2, width: width, height: height),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        player = AVPlayerView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        super.init()
        window.title = "Trim \(url.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        player.player = AVPlayer(url: url)
        player.controlsStyle = .floating
        window.contentView = player
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { self.beginTrimming() }
    }

    private func beginTrimming(attempt: Int = 0) {
        guard player.canBeginTrimming else {
            // The player takes a moment to load the file
            if attempt < 50, player.player?.currentItem?.status != .failed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.beginTrimming(attempt: attempt + 1) }
            } else {
                window.title = "This recording can't be trimmed"
            }
            return
        }
        player.beginTrimming { [weak self] result in
            guard let self else { return }
            if result == .okButton, let item = self.player.player?.currentItem {
                self.save(from: item.reversePlaybackEndTime, to: item.forwardPlaybackEndTime)
            } else {
                self.window.close()
            }
        }
    }

    func save(from start: CMTime, to end: CMTime) {
        let asset = AVURLAsset(url: url)
        let range = CMTimeRange(start: start.isValid ? start : .zero, end: end.isValid ? end : asset.duration)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            window.close()
            return
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".trim-\(UUID().uuidString).mp4")
        export.outputURL = temp
        export.outputFileType = .mp4
        export.timeRange = range
        window.title = "Saving \(url.lastPathComponent)…"
        export.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if export.status == .completed {
                    _ = try? FileManager.default.replaceItemAt(self.url, withItemAt: temp)
                } else {
                    try? FileManager.default.removeItem(at: temp)
                    let alert = NSAlert()
                    alert.messageText = "Couldn't trim the recording"
                    alert.informativeText = export.error?.localizedDescription ?? "The export failed."
                    alert.runModal()
                }
                self.window.close()
            }
        }
    }

    func close() { window.close() }

    func windowWillClose(_ notification: Notification) {
        player.player?.pause()
        onClose()
    }
}
