import AppKit
import AVFoundation

// The capture bar: a glass strip under the phones, the same material as the
// title bar, shown while the pointer is over the window and kept up while
// recording. Left: the target (both phones, or one), or Shot and Record when
// only one phone is open and idle. Middle: Shot and Record (when the target
// picker is shown), or the recording's Pause and Stop. Right: Captures and the
// capture settings, both native menus. Everything it opens (the menus and
// the saved thumbnail) drops below it, one at a time, never over a phone.
// The title bar above the phones is the window styler's and stays as it is.

private let barHeight: CGFloat = 48
private let barGap: CGFloat = 10
private let barRadius: CGFloat = 14
private let barPadding: CGFloat = 6
private let pollInterval = 1.0 / 15
private let fade = 0.15

final class CaptureBar: NSObject {
    private let window: NSWindow
    let capturer: Capturer
    /// The devices' frames in the window, titles, and watch flag, left to right
    var panes: () -> [(side: PairSide, frame: NSRect, title: String, isWatch: Bool)] = { [] }
    /// The phones' views, for picking a target by clicking one
    var views: () -> [(side: PairSide, view: MirrorView)] = { [] }
    /// After a target button, a click on a phone picks it instead of tapping it, for a few seconds
    private var pickUntil: Date?

    private let panel: NSPanel
    private let content: NSView
    private let glass: NSView
    private let tint = TintOverlay(cornerRadius: barRadius)
    private let toast: SavedToast
    private let capturesPopover = CapturesPopover()
    private let settingsPopover = CaptureSettingsPopover()
    private let ring = CaptureRing()
    private var permissionGuide: PermissionGuidePanel?

    // Idle
    private var targetButtons: [CaptureTarget: BarButton] = [:]
    private let track = NSView()
    private let trackPill = CALayer()
    private var lastPillTarget: CaptureTarget?
    private let shot = BarButton(symbol: "camera", title: "Shot", hint: "⌘S", tooltip: "Screenshot ⌘S")
    private let record = BarButton(symbol: nil, title: "Record", hint: "⌘R", tooltip: "Record ⌘R")
    private let recordDot = RecordDot(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
    private let captures = BarButton(symbol: "photo.on.rectangle", title: "Captures", tooltip: "Captures ⇧⌘C")
    private let more = BarButton(symbol: "ellipsis", title: "", tooltip: "Capture settings")

    var buttonFrames: (shot: NSRect, record: NSRect, captures: NSRect, more: NSRect) {
        (shot.frame, record.frame, captures.frame, more.frame)
    }
    // Recording
    private let liveDot = RecordDot(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
    private let timerLabel = NSTextField(labelWithString: "0:00")
    private let targetLabel = NSTextField(labelWithString: "")
    private let pause = BarButton(symbol: "pause.fill", title: "", tooltip: "Pause ⌥⌘R")
    private let stop = BarButton(symbol: "stop.fill", title: "", tooltip: "Stop recording and save ⌘R")

    private enum TintState: Equatable { case none, recording, paused }
    private var shown = false
    private var tintState: TintState = .none
    private var tinted: Bool { tintState != .none }
    private var timer: Timer?
    private var clockTimer: Timer?
    /// Keeps the bar up for screenshots in a test VM with no pointer
    private let forceShow = ProcessInfo.processInfo.environment["DMB_SHOW_BAR"] != nil

    init(window: NSWindow, capturer: Capturer) {
        self.window = window
        self.capturer = capturer
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: barHeight),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let made = makeGlass(cornerRadius: barRadius)
        glass = made.container
        content = made.content
        toast = SavedToast()
        super.init()
        configure(panel)
        let root = NSView(frame: panel.contentLayoutRect)
        root.wantsLayer = true
        glass.frame = root.bounds
        glass.autoresizingMask = [.width, .height]
        root.addSubview(glass)
        tint.frame = root.bounds
        tint.autoresizingMask = [.width, .height]
        root.addSubview(tint)
        panel.contentView = root
        content.frame = root.bounds
        build()

        capturer.onChange = { [weak self] in self?.refresh() }
        capturer.onSaved = { [weak self] in self?.toast.show($0, near: self) }
        capturer.onError = { [weak self] in self?.toast.showError($0, near: self) }
        toast.onClose = { [weak self] in self?.placeToast() }
        capturesPopover.onOpenFolder = { [weak self] in self?.showFolder() }
        capturesPopover.onAllowFolderAccess = { [weak self] in self?.showDownloadsPermissionGuide() }
        capturesPopover.onArchive = { [weak self] url in self?.capturer.archiveCapture(url) }
        capturesPopover.onTrim = { [weak self] url in self?.toast.openTrim(url: url) }
        capturesPopover.onClose = { [weak self] in self?.captures.selected = false }
        settingsPopover.onOpenFolder = { [weak self] in self?.showFolder() }
        settingsPopover.onChangeFolder = { [weak self] in self?.changeFolder() }
        settingsPopover.onClose = { [weak self] in self?.more.selected = false }
        ring.cornerRatio = { [weak self] in self?.capturer.cornerRatio() ?? 0.14 }
        ring.allPanes = { [weak self] in self?.targetRects(.both) ?? [] }

        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            center.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
        }
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    deinit {
        timer?.invalidate()
        clockTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private func configure(_ panel: NSPanel) {
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.alphaValue = 0
    }

    private func build() {
        track.wantsLayer = true
        track.layer?.cornerRadius = 10
        track.layer?.cornerCurve = .continuous
        track.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        trackPill.cornerRadius = 8.5
        trackPill.cornerCurve = .continuous
        trackPill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        track.layer?.addSublayer(trackPill)
        content.addSubview(track)
        for target in CaptureTarget.allCases {
            // The Pixel and the iPhone get different phones, so the icons tell them apart without labels
            let symbol: String = switch target {
            case .both: "rectangle.split.2x1"
            case .android: NSImage(systemSymbolName: "smartphone", accessibilityDescription: nil) != nil ? "smartphone" : "candybarphone"
            case .iphone: "iphone"
            }
            let button = BarButton(symbol: symbol, title: "")
            button.suppressSelectionFill = true
            button.onClick = { [weak self] in
                self?.choose(target)
            }
            targetButtons[target] = button
            track.addSubview(button)
        }

        record.iconSlot = true
        record.addSubview(recordDot)
        shot.onClick = { [weak self] in self?.takeScreenshot() }
        record.onClick = { [weak self] in self?.toggleRecording() }
        pause.onClick = { [weak self] in self?.capturer.togglePause() }
        stop.onClick = { [weak self] in self?.toggleRecording() }
        captures.onClick = { [weak self] in self?.showCaptures() }
        more.onClick = { [weak self] in self?.showSettings() }

        timerLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        targetLabel.font = .systemFont(ofSize: 13, weight: .medium)
        targetLabel.textColor = .secondaryLabelColor
        for view in [liveDot, timerLabel, targetLabel, shot, record, pause, stop, captures, more] as [NSView] {
            content.addSubview(view)
        }
    }

    // MARK: Actions

    func choose(_ target: CaptureTarget) {
        guard !capturer.isRecording else { return }
        capturer.target = target
        ring.flash(rects: targetRects(target))
    }

    // MARK: Picking

    private func startPicking() {
        guard !capturer.isRecording, panes().count > 1 else { return }
        pickUntil = Date().addingTimeInterval(5)
        for (side, view) in views() {
            view.picking = true
            view.intercept = { [weak self] in self?.pick(side) ?? false }
        }
        updatePick()
    }

    private func stopPicking() {
        guard pickUntil != nil else { return }
        pickUntil = nil
        for (_, view) in views() {
            view.picking = false
            view.intercept = nil
        }
        ring.pick(rects: [], parent: window)
    }

    /// A click on a phone while picking: that phone becomes the target
    private func pick(_ side: PairSide) -> Bool {
        guard let until = pickUntil, Date() < until else {
            stopPicking()
            return false
        }
        stopPicking()
        choose(side == .android ? .android : .iphone)
        return true
    }

    /// Called at each tick while picking: the phone under the pointer, else the target, is outlined
    private func updatePick() {
        guard let until = pickUntil else { return }
        guard Date() < until, !capturer.isRecording else { return stopPicking() }
        let mouse = NSEvent.mouseLocation
        let hovered = panes().first { $0.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY).contains(mouse) }
        let rects = hovered.map { targetRects($0.side == .android ? .android : .iphone) } ?? targetRects(capturer.target)
        ring.pick(rects: rects, parent: window)
    }

    func takeScreenshot(_ target: CaptureTarget? = nil) {
        do { try capturer.screenshot(target) } catch { toast.showError(error.localizedDescription, near: self) }
    }

    func toggleRecording() {
        stopPicking()
        capturesPopover.dismiss()
        settingsPopover.dismiss()
        if capturer.isRecording {
            capturer.stopRecording()
        } else {
            do { try capturer.startRecording() } catch { toast.showError(error.localizedDescription, near: self) }
        }
    }

    // MARK: State

    /// The window's phones on screen, for the target's ring
    private func targetRects(_ target: CaptureTarget) -> [NSRect] {
        let all = panes()
        let sides = target.sides(from: all.map(\.side))
        return all.filter { sides.contains($0.side) }.map { $0.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY) }
    }

    /// Short names for the target buttons: each device's first word (`Pixel`, `iPhone`), or `Watch` for a round watch
    private func shortTitle(_ side: PairSide) -> String {
        let pane = panes().first { $0.side == side }
        let fallback = side == .android ? "Android" : "iPhone"
        return Self.shortTitle(title: pane?.title ?? fallback, isWatch: pane?.isWatch ?? false)
    }

    static func shortTitle(title: String, isWatch: Bool) -> String {
        if isWatch { return "Watch" }
        return title.split(separator: " ").first.map(String.init) ?? title
    }

    static func barTintColor(recording: Bool, paused: Bool) -> NSColor? {
        guard recording else { return nil }
        return paused
            ? NSColor.systemOrange.withAlphaComponent(0.16)
            : NSColor.systemRed.withAlphaComponent(0.13)
    }

    private func refresh() {
        let recording = capturer.isRecording
        let paused = recording && capturer.isPaused
        let nextTint: TintState = !recording ? .none : (paused ? .paused : .recording)
        if nextTint != tintState {
            tintState = nextTint
            tint.color = Self.barTintColor(recording: recording, paused: paused)
        }
        let currentPanes = panes()
        let sides = currentPanes.map(\.side)
        let rightIsWatch = currentPanes.first { $0.side == .iphone }?.isWatch ?? false
        for (target, button) in targetButtons {
            button.selected = capturer.target == target
            switch target {
            case .both: button.setTitle("Both")
            case .android: button.setTitle(shortTitle(.android))
            case .iphone:
                button.setSymbol(rightIsWatch ? "applewatch" : "iphone")
                button.setTitle(shortTitle(.iphone))
            }
            button.isHidden = target != .both && !sides.contains(target == .android ? .android : .iphone)
        }
        // A window of one phone has nothing to choose
        track.isHidden = recording || sides.count < 2
        record.isHidden = recording
        pause.isHidden = !recording
        stop.isHidden = !recording
        liveDot.isHidden = !recording
        timerLabel.isHidden = !recording
        targetLabel.isHidden = !recording
        liveDot.color = paused ? .systemOrange : .systemRed
        liveDot.pulsing = recording && !paused
        liveDot.dimmed = false
        timerLabel.textColor = paused ? .secondaryLabelColor : .labelColor
        targetLabel.textColor = paused ? .systemOrange : .secondaryLabelColor
        targetLabel.font = .systemFont(ofSize: 13, weight: paused ? .semibold : .medium)
        pause.setSymbol(paused ? "play.fill" : "pause.fill")
        pause.tint = paused ? .systemOrange : nil
        pause.toolTip = paused ? "Resume ⌥⌘R" : "Pause ⌥⌘R"
        stop.tint = .systemRed
        if let target = capturer.recordingTarget {
            targetLabel.stringValue = paused ? "Paused"
                : target == .both ? "Both" : shortTitle(target == .android ? .android : .iphone)
        }
        captures.badge = capturer.unseen
        if recording {
            updateClock()
            if clockTimer == nil {
                let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.updateClock() }
                RunLoop.main.add(timer, forMode: .common)
                clockTimer = timer
            }
        } else {
            clockTimer?.invalidate()
            clockTimer = nil
        }
        ring.recording(rects: recording ? targetRects(capturer.recordingTarget ?? .both) : [], paused: paused, parent: window)
        layout()
    }

    func layoutForTesting() { refresh() }

    private func updateClock() {
        timerLabel.stringValue = clock(capturer.elapsed)
        timerLabel.sizeToFit()
        layout()
    }

    // MARK: Layout

    /// The phones' union on screen
    private var phones: NSRect {
        let rects = panes().map { $0.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY) }
        return rects.dropFirst().reduce(rects.first ?? window.frame) { $0.union($1) }
    }

    /// The bar spans the phones edge to edge, just under them; with no room
    /// under them on the screen it sits over their bottom edge
    var barFrame: NSRect {
        let under = phones
        let width = max(under.width, minimumWidth)
        var frame = NSRect(x: (under.midX - width / 2).rounded(), y: under.minY - barGap - barHeight,
                           width: width, height: barHeight)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if frame.minY < visible.minY { frame.origin.y = under.minY + barGap }
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        }
        return frame
    }

    /// Icons only, when the labels do not fit the phones' width
    private var compact = false
    private var minimumWidth: CGFloat { compact ? 300 : 0 }
    private var allButtons: [BarButton] { [shot, record, captures, more, pause, stop] + Array(targetButtons.values) }

    /// Whether the bar with its labels is wider than `width`
    private func labelsOverflow(_ width: CGFloat) -> Bool {
        for button in allButtons { button.compact = false }
        var left: CGFloat = 0
        if !track.isHidden {
            left += 4 + CaptureTarget.allCases.compactMap { targetButtons[$0] }.filter { !$0.isHidden }.map(\.frame.width).reduce(0, +)
        }
        if !liveDot.isHidden {
            timerLabel.sizeToFit()
            targetLabel.sizeToFit()
            left += 8 + 9 + 8 + timerLabel.frame.width + 8 + targetLabel.frame.width
        }
        let middle = [shot, record, pause, stop].filter { !$0.isHidden }
        let middleWidth = middle.map(\.frame.width).reduce(0, +) + CGFloat(max(0, middle.count - 1)) * 4
        let right = more.frame.width + captures.frame.width
        let leftGap: CGFloat = left > 0 ? 16 : 0
        return barPadding * 2 + left + leftGap + middleWidth + 16 + right > width
    }

    private func layout() {
        compact = labelsOverflow(phones.width)
        for button in allButtons { button.compact = compact }
        let size = barFrame.size
        let y = ((size.height - BarButton.height) / 2).rounded()
        // Left group
        var x = barPadding
        if !track.isHidden {
            var tx: CGFloat = 2
            for target in CaptureTarget.allCases {
                guard let button = targetButtons[target], !button.isHidden else { continue }
                button.frame.origin = NSPoint(x: tx, y: 0)
                tx += button.frame.width
            }
            track.frame = NSRect(x: x, y: y, width: tx + 2, height: BarButton.height)
            updateTrackPill(animated: lastPillTarget != nil && lastPillTarget != capturer.target)
            lastPillTarget = capturer.target
            x += tx + 2
        }
        if !liveDot.isHidden {
            x += 8
            liveDot.frame.origin = NSPoint(x: x, y: (size.height - 9) / 2)
            x += 9 + 8
            timerLabel.sizeToFit()
            timerLabel.frame.origin = NSPoint(x: x, y: (size.height - timerLabel.frame.height) / 2)
            x += timerLabel.frame.width
            if !compact || capturer.isPaused {
                targetLabel.isHidden = false
                targetLabel.sizeToFit()
                x += 8
                targetLabel.frame.origin = NSPoint(x: x, y: (size.height - targetLabel.frame.height) / 2)
                x += targetLabel.frame.width
            } else {
                targetLabel.isHidden = true
            }
        }
        let leftEnd = x
        let hasLeftGroup = !track.isHidden || !liveDot.isHidden
        // Right group, from the right edge
        var rx = size.width - barPadding
        for button in [more, captures] {
            rx -= button.frame.width
            button.frame.origin = NSPoint(x: rx, y: y)
        }
        let rightStart = rx
        // Middle group: flush left with flexible space before Captures when there
        // is no left group (single phone, idle); centered between left and right otherwise.
        let middle = ([shot, record, pause, stop] as [BarButton]).filter { !$0.isHidden }
        let middleWidth = middle.map(\.frame.width).reduce(0, +) + CGFloat(max(0, middle.count - 1)) * 4
        var mx: CGFloat
        if hasLeftGroup {
            mx = ((size.width - middleWidth) / 2).rounded()
            mx = min(max(mx, leftEnd + 8), rightStart - 8 - middleWidth)
        } else {
            mx = barPadding
        }
        for button in middle {
            button.frame.origin = NSPoint(x: mx, y: y)
            mx += button.frame.width + 4
        }
        // Record's dot sits where an icon would
        recordDot.frame.origin = NSPoint(x: (record.icon.frame.midX - 6).rounded(), y: (record.icon.frame.midY - 6).rounded())
        if shown { panel.setFrame(barFrame, display: true) }
    }

    private func updateTrackPill(animated: Bool) {
        guard let active = targetButtons[capturer.target], !active.isHidden else {
            trackPill.isHidden = true
            return
        }
        trackPill.isHidden = false
        let targetFrame = active.frame.insetBy(dx: 0, dy: 2)
        let targetBounds = CGRect(origin: .zero, size: targetFrame.size)
        let targetPos = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        if !animated {
            trackPill.removeAnimation(forKey: "pillSlide")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackPill.bounds = targetBounds
            trackPill.position = targetPos
            CATransaction.commit()
            return
        }
        let fromBounds = trackPill.presentation()?.bounds ?? trackPill.bounds
        let fromPos = trackPill.presentation()?.position ?? trackPill.position
        trackPill.removeAnimation(forKey: "pillSlide")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackPill.bounds = targetBounds
        trackPill.position = targetPos
        CATransaction.commit()

        let bAnim = CABasicAnimation(keyPath: "bounds")
        bAnim.fromValue = NSValue(rect: fromBounds)
        bAnim.toValue = NSValue(rect: targetBounds)
        let pAnim = CABasicAnimation(keyPath: "position")
        pAnim.fromValue = NSValue(point: fromPos)
        pAnim.toValue = NSValue(point: targetPos)
        let group = CAAnimationGroup()
        group.animations = [bAnim, pAnim]
        group.duration = 0.20
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
        trackPill.add(group, forKey: "pillSlide")
    }

    // MARK: Showing

    @objc private func windowChanged() {
        if shown { panel.setFrame(barFrame, display: true) }
        placeToast()
        refresh()
    }

    private var canShow: Bool {
        window.isVisible && !window.isMiniaturized && !window.styleMask.contains(.fullScreen) && !panes().isEmpty
    }

    /// Decides whether the capture bar should stay visible for the pointer.
    /// Hovering a mirror pane reveals it; once visible (or while ⌘ is held),
    /// crossing transparent cutouts inside the window or the gap down to the
    /// bar keeps it open unless another window sits above Twin there.
    static func shouldShow(
        mouse: NSPoint,
        windowFrame: NSRect,
        barFrame: NSRect,
        shown: Bool,
        commandHeld: Bool,
        overOwnWindow: Bool,
        overBarOrToast: Bool,
        isWindowAboveMirror: () -> Bool
    ) -> Bool {
        if overOwnWindow || overBarOrToast { return true }
        guard shown || commandHeld else { return false }
        let bridge = windowFrame.union(barFrame).insetBy(dx: -4, dy: -barGap)
        guard bridge.contains(mouse) else { return false }
        return !isWindowAboveMirror()
    }

    private func isWindowAboveMirror(_ number: Int, ownWindowNumbers: [Int]) -> Bool {
        if number == 0 || ownWindowNumbers.contains(number) { return false }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                              CGWindowID(window.windowNumber)) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? Int) == number }
    }

    private func tick() {
        guard canShow else {
            if shown { hide() }
            return
        }
        let mouse = NSEvent.mouseLocation
        let top = NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)
        let ours = [window.windowNumber, panel.windowNumber, toast.panel.windowNumber,
                    capturesPopover.panel.windowNumber, settingsPopover.panel.windowNumber]
        let overWindow = window.frame.contains(mouse) && ours.contains(top)
        let overBar = shown && panel.frame.insetBy(dx: -4, dy: -barGap).contains(mouse)
        let overToast = toast.isShown && toast.panel.frame.contains(mouse)
        let commandHeld = NSEvent.modifierFlags.contains(.command)
        let hoverWant = Self.shouldShow(
            mouse: mouse,
            windowFrame: window.frame,
            barFrame: shown ? panel.frame : barFrame,
            shown: shown,
            commandHeld: commandHeld,
            overOwnWindow: overWindow,
            overBarOrToast: overBar || overToast,
            isWindowAboveMirror: { self.isWindowAboveMirror(top, ownWindowNumbers: ours) }
        )
        let want = hoverWant || capturer.isRecording
            || capturesPopover.isShown || settingsPopover.isShown || forceShow
        if want && !shown { show() } else if !want && shown { hide() }
        if shown && panel.level != window.level { panel.level = window.level }
        updatePick()
    }

    private func show() {
        shown = true
        layout()
        panel.setFrame(barFrame, display: true)
        panel.level = window.level
        panel.ignoresMouseEvents = false
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fade
            panel.animator().alphaValue = 1
        }
    }

    private func hide() {
        shown = false
        capturesPopover.dismiss()
        settingsPopover.dismiss()
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fade
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.shown else { return }
            self.window.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
        })
    }

    /// Where the saved thumbnail goes: under the bar at its right end, or
    /// above it when the bar sits low on the screen
    func toastOrigin(for size: NSSize) -> NSPoint {
        let bar = barFrame
        var origin = NSPoint(x: bar.maxX - size.width, y: bar.minY - barGap - size.height)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if origin.y < visible.minY { origin.y = bar.maxY + barGap }
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        }
        return origin
    }

    var parentWindow: NSWindow { window }

    private func placeToast() { toast.reposition(near: self) }

    // MARK: Test hook

    /// With `DMB_CAPTURE_TEST` set, `ui …` lines on the capture socket drive
    /// the bar in a test VM, where no pointer reaches it
    static let testing = ProcessInfo.processInfo.environment["DMB_CAPTURE_TEST"] != nil

    func test(_ words: [String]) -> String {
        func seconds(_ i: Int) -> CMTime? { i < words.count ? Double(words[i]).map { CMTime(seconds: $0, preferredTimescale: 600) } : nil }
        switch words.first ?? "" {
        case "captures": DispatchQueue.main.async { self.showCaptures() }
        case "captures-earlier": DispatchQueue.main.async { self.showCaptures(showEarlier: true) }
        case "settings": DispatchQueue.main.async { self.showSettings() }
        case "close":
            capturesPopover.dismiss()
            settingsPopover.dismiss()
            toast.dismiss()
            toast.trim?.close()
        case "target":
            guard words.count > 1, let target = CaptureTarget(argument: words[1]) else { return "error use ui target both|android|iphone" }
            choose(target)
        case "pause": capturer.togglePause()
        case "state":
            return "ok recording=\(capturer.isRecording) paused=\(capturer.isPaused) tint=\(tinted) bar=\(shown) "
                + "target=\(capturer.target.rawValue) frame=\(NSStringFromRect(panel.frame)) toast=\(toast.isShown)"
        case "pick":
            // `ui pick` starts picking as a target button does; `ui pick android` clicks that phone
            if words.count > 1, let side = CaptureTarget(argument: words[1]), side != .both {
                return pick(side == .android ? .android : .iphone) ? "ok picked" : "ok not picking"
            }
            choose(capturer.target)
            startPicking()
        case "touch":
            // `ui touch android 0.5 0.3 down|up`: a touch at that point, 0 to 1 from the top left
            guard words.count > 4, let side = CaptureTarget(argument: words[1]), let x = Double(words[2]), let y = Double(words[3]),
                  let view = views().first(where: { ($0.side == .android) == (side == .android) })?.view
            else { return "error use ui touch android|iphone <x> <y> down|up" }
            view.setTouch(CGPoint(x: x, y: y), down: words[4] == "down")
        case "error": toast.showError(CaptureError.noFrames.localizedDescription, near: self)
        case "trim": toast.openTrim()
        case "quit": DispatchQueue.main.async { NSApp.terminate(nil) }
        case "trim-save":
            guard let from = seconds(1), let to = seconds(2), let trim = toast.trim else { return "error use ui trim-save <from> <to> with Trim open" }
            trim.save(from: from, to: to)
        default: return "error use ui captures|settings|close|target|pick|touch|pause|state|error|trim|trim-save|quit"
        }
        return "ok"
    }

    // MARK: Popovers

    func showCaptures(showEarlier: Bool = false) {
        if capturesPopover.isShown {
            if showEarlier {
                capturesPopover.setShowingEarlier(true)
            } else {
                capturesPopover.dismiss()
            }
            return
        }
        settingsPopover.dismiss()
        toast.dismiss()
        if !shown { show() }
        capturer.markSeen()
        captures.selected = true
        let status = capturer.recentGrouped()
        capturesPopover.show(sections: status.sections, folder: capturer.settings.folder,
                             permissionDenied: status.permissionDenied,
                             showEarlierInitially: showEarlier,
                             near: captures, in: panel, parent: window)
    }

    private func showDownloadsPermissionGuide() {
        if PermissionStateStore.probeDownloadsAccess() {
            return
        }
        let guide = PermissionGuidePanel(permission: .downloads)
        guide.onDismiss = { [weak self] in self?.permissionGuide = nil }
        permissionGuide = guide
        guide.show(openSystemSettings: true)
    }

    @objc private func showFolder() {
        let folder = capturer.settings.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    func showSettings() {
        if settingsPopover.isShown {
            settingsPopover.dismiss()
            return
        }
        capturesPopover.dismiss()
        toast.dismiss()
        if !shown { show() }
        settingsPopover.sync(from: capturer.settings) { [weak self] mutate in
            guard let self else { return }
            mutate(&self.capturer.settings)
        }
        more.selected = true
        settingsPopover.show(near: more, in: panel, parent: window)
    }

    @objc private func changeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Screenshots and recordings go in a folder per day inside this one."
        panel.directoryURL = capturer.settings.folder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.capturer.settings.folder = url
        }
    }
}

/// The red ring around the phones being recorded, outside their panes so it
/// never shows in the video; a crisp accent-blue ring glides around a chosen
/// or hovered target with concentric continuous corners matching the phone.
final class CaptureRing {
    var cornerRatio: () -> CGFloat = { 0.14 }
    var allPanes: () -> [NSRect] = { [] }

    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private let hostView = NSView()
    private let ringLayer = CALayer()
    private weak var parent: NSWindow?
    private var recordingRects: [NSRect] = []
    /// The phones a click would pick, outlined while picking
    private var pickRects: [NSRect] = []
    private var isVisible = false
    private var closeToken = 0
    /// Debounces rapid non-recording target switches, cancelling intermediate moves
    private var pendingMove: DispatchWorkItem?
    /// Cancels stale flash fade-outs whenever a newer target arrives
    private var fadeOutWork: DispatchWorkItem?
    private var committedRect: NSRect = .zero
    private var committedColor: CGColor?
    private var committedOpacity: Float = 0

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        hostView.wantsLayer = true
        ringLayer.borderWidth = 2.5
        ringLayer.cornerCurve = .continuous
        ringLayer.opacity = 0
        hostView.layer?.addSublayer(ringLayer)
        panel.contentView = hostView
    }

    func recording(rects: [NSRect], paused: Bool = false, parent: NSWindow) {
        self.parent = parent
        guard rects != recordingRects || paused != self.paused else { return }
        recordingRects = rects
        self.paused = paused
        pendingMove?.cancel()
        pendingMove = nil
        if !rects.isEmpty {
            fadeOutWork?.cancel()
            fadeOutWork = nil
        }
        update()
    }

    /// A paused recording's ring fades
    private var paused = false

    func flash(rects: [NSRect]) {
        guard recordingRects.isEmpty, let parent = parent ?? NSApp.windows.first(where: { $0 is MirrorWindow }) else { return }
        self.parent = parent
        fadeOutWork?.cancel()
        scheduleDraw(rects, color: .controlAccentColor, opacity: 1, debounce: isVisible)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.fadeOutWork = nil
            self.update()
        }
        fadeOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
    }

    /// Outlines `rects` until `pick([])`; a recording's ring wins
    func pick(rects: [NSRect], parent: NSWindow) {
        self.parent = parent
        guard rects != pickRects else { return }
        pickRects = rects
        if !rects.isEmpty {
            fadeOutWork?.cancel()
            fadeOutWork = nil
        }
        if !rects.isEmpty || fadeOutWork == nil { update() }
    }

    static func recordingStyle(paused: Bool) -> (color: NSColor, opacity: Float) {
        paused ? (.systemOrange, 0.85) : (.systemRed, 1)
    }

    private func update() {
        if !recordingRects.isEmpty {
            let style = Self.recordingStyle(paused: paused)
            draw(recordingRects, color: style.color, opacity: style.opacity)
        } else if !pickRects.isEmpty {
            scheduleDraw(pickRects, color: .controlAccentColor, opacity: 1, debounce: isVisible)
        } else {
            close()
        }
    }

    /// Coalesces rapid switches so intermediate moves that never started are dropped
    private func scheduleDraw(_ rects: [NSRect], color: NSColor, opacity: Float, debounce: Bool) {
        pendingMove?.cancel()
        pendingMove = nil
        guard debounce else {
            draw(rects, color: color, opacity: opacity)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingMove = nil
            self.draw(rects, color: color, opacity: opacity)
        }
        pendingMove = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055, execute: work)
    }

    private func draw(_ rects: [NSRect], color: NSColor, opacity: Float) {
        guard let parent, let first = rects.first else { close(); return }
        closeToken += 1
        // Size the transparent overlay across all visible phones so the ring layer
        // slides smoothly between Both, Android, and iPhone without window jumps
        let all = allPanes()
        let canvasBase = all.isEmpty ? rects : all
        let margin: CGFloat = 10
        let panelFrame = canvasBase.dropFirst().reduce(canvasBase[0]) { $0.union($1) }.insetBy(dx: -margin, dy: -margin)
        if panel.frame != panelFrame {
            panel.setFrame(panelFrame, display: false)
            hostView.frame = NSRect(origin: .zero, size: panelFrame.size)
        }

        // Hug the target phone(s) 3.5 pt outside their screen edge with concentric continuous corners
        let outset: CGFloat = 3.5
        let targetUnion = rects.dropFirst().reduce(first) { $0.union($1) }
        let localRect = targetUnion.offsetBy(dx: -panelFrame.minX, dy: -panelFrame.minY).insetBy(dx: -outset, dy: -outset)
        let phoneRadius = (min(first.width, first.height) * cornerRatio()).rounded()
        let ringRadius = phoneRadius + outset
        let targetCG = color.cgColor

        // Skip redundant redraws when already at the exact target state
        if isVisible, localRect == committedRect, committedOpacity == opacity,
           let committedColor, committedColor == targetCG {
            return
        }

        panel.level = parent.level
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)

        let wasVisible = isVisible
        isVisible = true
        committedRect = localRect
        committedColor = targetCG
        committedOpacity = opacity

        let targetBounds = CGRect(origin: .zero, size: localRect.size)
        let targetPos = CGPoint(x: localRect.midX, y: localRect.midY)

        if !wasVisible {
            // Appearing fresh: snap geometry immediately and fade in cleanly
            ringLayer.removeAnimation(forKey: "ringMove")
            ringLayer.removeAnimation(forKey: "ringFade")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ringLayer.bounds = targetBounds
            ringLayer.position = targetPos
            ringLayer.cornerRadius = ringRadius
            ringLayer.borderColor = targetCG
            ringLayer.opacity = opacity
            CATransaction.commit()

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = opacity
            fade.duration = 0.14
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ringLayer.add(fade, forKey: "ringFade")
            return
        }

        // Retarget atomically from current on-screen presentation so bounds and position stay locked
        let pres = ringLayer.presentation() ?? ringLayer
        let fromBounds = pres.bounds
        let fromPos = pres.position
        let fromRadius = pres.cornerRadius
        let fromColor = pres.borderColor ?? targetCG
        let fromOpacity = pres.opacity

        ringLayer.removeAnimation(forKey: "ringMove")
        ringLayer.removeAnimation(forKey: "ringFade")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.bounds = targetBounds
        ringLayer.position = targetPos
        ringLayer.cornerRadius = ringRadius
        ringLayer.borderColor = targetCG
        ringLayer.opacity = opacity
        CATransaction.commit()

        let bAnim = CABasicAnimation(keyPath: "bounds")
        bAnim.fromValue = NSValue(rect: fromBounds)
        bAnim.toValue = NSValue(rect: targetBounds)
        let pAnim = CABasicAnimation(keyPath: "position")
        pAnim.fromValue = NSValue(point: fromPos)
        pAnim.toValue = NSValue(point: targetPos)
        let rAnim = CABasicAnimation(keyPath: "cornerRadius")
        rAnim.fromValue = fromRadius
        rAnim.toValue = ringRadius
        let cAnim = CABasicAnimation(keyPath: "borderColor")
        cAnim.fromValue = fromColor
        cAnim.toValue = targetCG
        let oAnim = CABasicAnimation(keyPath: "opacity")
        oAnim.fromValue = fromOpacity
        oAnim.toValue = opacity

        let group = CAAnimationGroup()
        group.animations = [bAnim, pAnim, rAnim, cAnim, oAnim]
        group.duration = 0.20
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
        ringLayer.add(group, forKey: "ringMove")
    }

    private func close() {
        pendingMove?.cancel()
        pendingMove = nil
        guard isVisible else { return }
        isVisible = false
        committedOpacity = 0
        closeToken += 1
        let token = closeToken
        let fromOpacity = ringLayer.presentation()?.opacity ?? ringLayer.opacity
        ringLayer.removeAnimation(forKey: "ringMove")
        ringLayer.removeAnimation(forKey: "ringFade")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.opacity = 0
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isVisible, self.closeToken == token else { return }
            self.parent?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = 0
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ringLayer.add(fade, forKey: "ringFade")
        CATransaction.commit()
    }
}

/// Small pictures of saved captures for the Captures menu, made once
final class CaptureThumbnails {
    static let shared = CaptureThumbnails()
    private var cache: [String: NSImage] = [:]

    /// The capture's first frame fitted and centered in a `size` square, so
    /// rows of portrait and landscape captures line up
    func image(for url: URL, size: CGFloat) -> NSImage? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let key = "\(url.path)|\(size)|\(modified.timeIntervalSince1970)"
        if let cached = cache[key] { return cached }
        var picture: CGImage?
        if url.pathExtension.lowercased() == "mp4" {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: size * 4, height: size * 4)
            picture = try? generator.copyCGImage(at: .zero, actualTime: nil)
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: size * 4,
            ] as CFDictionary)
        }
        guard let picture, picture.width > 0, picture.height > 0 else { return nil }
        let scale = size / CGFloat(max(picture.width, picture.height))
        let fitted = NSSize(width: (CGFloat(picture.width) * scale).rounded(), height: (CGFloat(picture.height) * scale).rounded())
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let frame = NSRect(x: ((rect.width - fitted.width) / 2).rounded(), y: ((rect.height - fitted.height) / 2).rounded(),
                               width: fitted.width, height: fitted.height)
            NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3).addClip()
            NSGraphicsContext.current?.cgContext.draw(picture, in: frame)
            return true
        }
        cache[key] = image
        return image
    }
}
