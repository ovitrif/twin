import AppKit
import AVFoundation
import CoreGraphics

// Floating Liquid Glass companion docked beneath macOS System Settings when
// Twin needs a privacy permission (Local Network, Downloads Folder, or Camera).
// Tracks System Settings' window via CGWindowListCopyWindowInfo (which needs
// no Accessibility or Screen Recording permission) and auto-dismisses once the
// permission is granted or System Settings closes.

public enum TwinPermission: String, CaseIterable {
    case localNetwork = "local-network"
    case downloads = "downloads"
    case camera = "camera"

    public var settingsURL: URL {
        switch self {
        case .localNetwork:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
        case .downloads:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
        case .camera:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!
        }
    }

    var targetAppName: String {
        switch self {
        case .localNetwork: return "Twin"
        case .downloads, .camera: return "Twin Mirror"
        }
    }

    var paneSubtitle: String {
        switch self {
        case .localNetwork: return "Privacy & Security  Local Network"
        case .downloads: return "Privacy & Security  Files & Folders"
        case .camera: return "Privacy & Security  Camera"
        }
    }

    /// Segments rendered in the top prompt row: `(text, emphasized)`
    var instructionSegments: [(String, Bool)] {
        switch self {
        case .localNetwork:
            return [("Toggle ", false), ("Twin", true), (" on in the ", false), ("Local Network", true), (" list", false)]
        case .downloads:
            return [("Expand ", false), ("Twin Mirror", true), (" and toggle ", false), ("Downloads Folder", true), (" on", false)]
        case .camera:
            return [("Toggle ", false), ("Twin Mirror", true), (" on in the ", false), ("Camera", true), (" list", false)]
        }
    }

    /// Whether macOS exposes a live grant check we can poll while System Settings is open
    var supportsLiveCheck: Bool {
        switch self {
        case .downloads, .camera: return true
        case .localNetwork: return false
        }
    }
}

/// Pure geometry helpers for docking the companion panel under System Settings
public enum PermissionGuideLayout {
    static let panelHeight: CGFloat = 104
    static let minPanelWidth: CGFloat = 380
    static let maxPanelWidth: CGFloat = 460
    static let gap: CGFloat = 10
    static let screenMargin: CGFloat = 12

    /// Converts a CoreGraphics global window rect (top-left origin, Y down)
    /// into AppKit screen coordinates (bottom-left origin, Y up).
    public static func appKitRect(fromCGRect cgRect: CGRect, primaryScreenHeight: CGFloat) -> NSRect {
        NSRect(
            x: cgRect.origin.x,
            y: primaryScreenHeight - (cgRect.origin.y + cgRect.size.height),
            width: cgRect.size.width,
            height: cgRect.size.height
        )
    }

    /// Computes the docked panel frame below System Settings (aligned with its
    /// right-hand list column), flipping above if near the screen bottom, or
    /// centering near the bottom of `visibleFrame` when System Settings isn't
    /// visible yet.
    public static func panelFrame(
        settingsFrame: NSRect?,
        visibleFrame: NSRect
    ) -> NSRect {
        let width: CGFloat
        if let s = settingsFrame {
            // System Settings' sidebar is ~215 pt wide; align the card under
            // the right-hand permissions pane when wide enough.
            let rightPaneWidth = s.width - 220
            let preferred = rightPaneWidth >= minPanelWidth ? rightPaneWidth : s.width - 24
            width = min(maxPanelWidth, max(minPanelWidth, preferred)).rounded()
        } else {
            width = 430
        }

        let size = NSSize(width: min(width, max(280, visibleFrame.width - screenMargin * 2)), height: panelHeight)
        guard let s = settingsFrame else {
            return NSRect(
                x: (visibleFrame.midX - size.width / 2).rounded(),
                y: (visibleFrame.minY + 96).rounded(),
                width: size.width,
                height: size.height
            )
        }

        var x = s.maxX - size.width - 14
        if s.width - size.width < 40 {
            x = s.midX - size.width / 2
        }
        var y = s.minY - gap - size.height
        if y < visibleFrame.minY + screenMargin {
            let above = s.maxY + gap
            if above + size.height <= visibleFrame.maxY - screenMargin {
                y = above
            } else {
                y = visibleFrame.minY + screenMargin
            }
        }
        x = min(max(x, visibleFrame.minX + screenMargin), visibleFrame.maxX - size.width - screenMargin)
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

/// Persistent status hint written by `Twin Mirror` whenever it checks or accesses
/// `~/Downloads` so `twin-app` can show Downloads permission status without
/// triggering a duplicate TCC prompt under `Twin.app`.
public enum PermissionStateStore {
    private static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/twin/permissions.json")
    }

    public static func recordDownloadsAccess(granted: Bool) {
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var dict = (try? Data(contentsOf: url))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        dict["downloadsGranted"] = granted
        dict["downloadsUpdatedUnix"] = Date().timeIntervalSince1970
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Probes `~/Downloads` from inside `Twin Mirror.app`.
    /// - If status is undetermined, macOS shows the one-time system dialog.
    /// - If already allowed, returns `true` immediately.
    /// - If denied (`EPERM`), returns `false` immediately without prompting.
    @discardableResult
    public static func probeDownloadsAccess() -> Bool {
        let downloads = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: downloads.path)
            recordDownloadsAccess(granted: true)
            return true
        } catch let error as NSError {
            let denied = isPermissionDenied(error)
            if denied { recordDownloadsAccess(granted: false) }
            return !denied
        }
    }

    public static func isPermissionDenied(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionDenied(underlying)
        }
        return false
    }
}

/// Floating Liquid Glass companion panel docked under macOS System Settings.
public final class PermissionGuidePanel: NSObject {
    public let permission: TwinPermission
    public let panel: NSPanel
    public var onDismiss: (() -> Void)?

    private static let dismissNotification = Notification.Name("tech.masivo.twin.permissionGuide.dismiss")
    private let instanceID = UUID().uuidString
    private let content: NSView
    private let arrowView = NSImageView()
    private let instructionLabel = NSTextField(labelWithString: "")
    private let closeButton = GuideCloseButton()
    private let rowCard = GuideRowCard()
    private let appIconView = NSImageView()
    private let appNameLabel = NSTextField(labelWithString: "")
    private let paneLabel = NSTextField(labelWithString: "")
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let doneButton = GuideActionButton(title: "Done")

    private var trackTimer: Timer?
    private var pollTimer: Timer?
    private var keyMonitor: Any?
    private var sawSystemSettings = false
    private var openedAt = Date()
    private var dismissed = false
    private var grantedShown = false
    private let testMode = ProcessInfo.processInfo.environment["DMB_PERMISSION_GUIDE_TEST"] != nil

    public init(permission: TwinPermission) {
        self.permission = permission
        let initial = NSRect(x: 0, y: 0, width: 430, height: PermissionGuideLayout.panelHeight)
        panel = NSPanel(
            contentRect: initial,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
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

        super.init()
        build()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalDismiss(_:)),
            name: Self.dismissNotification,
            object: nil
        )
    }

    deinit {
        stopTimers()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func build() {
        arrowView.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)
        arrowView.symbolConfiguration = .init(pointSize: 14, weight: .bold)
        arrowView.contentTintColor = NSColor(srgbRed: 94 / 255, green: 200 / 255, blue: 240 / 255, alpha: 1)
        arrowView.wantsLayer = true
        content.addSubview(arrowView)

        let attributed = NSMutableAttributedString()
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let boldAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        for (segment, bold) in permission.instructionSegments {
            attributed.append(NSAttributedString(string: segment, attributes: bold ? boldAttrs : baseAttrs))
        }
        instructionLabel.attributedStringValue = attributed
        instructionLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(instructionLabel)

        closeButton.onClick = { [weak self] in self?.dismiss() }
        content.addSubview(closeButton)

        content.addSubview(rowCard)

        appIconView.image = Self.loadTwinIcon()
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        rowCard.addSubview(appIconView)

        appNameLabel.stringValue = permission.targetAppName
        appNameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        appNameLabel.textColor = .labelColor
        rowCard.addSubview(appNameLabel)

        paneLabel.stringValue = permission.paneSubtitle
        paneLabel.font = .systemFont(ofSize: 11, weight: .medium)
        paneLabel.textColor = .tertiaryLabelColor
        rowCard.addSubview(paneLabel)

        statusIcon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        statusIcon.isHidden = true
        rowCard.addSubview(statusIcon)

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.stringValue = permission.supportsLiveCheck ? "Waiting…" : ""
        statusLabel.isHidden = !permission.supportsLiveCheck
        rowCard.addSubview(statusLabel)

        doneButton.isHidden = permission.supportsLiveCheck
        doneButton.onClick = { [weak self] in self?.dismiss() }
        rowCard.addSubview(doneButton)

        layoutContent()
    }

    private func layoutContent() {
        let w = content.bounds.width
        let pad: CGFloat = 14

        arrowView.frame = NSRect(x: pad, y: 14, width: 18, height: 18)
        closeButton.frame = NSRect(x: w - pad - 22, y: 11, width: 22, height: 22)
        instructionLabel.frame = NSRect(
            x: arrowView.frame.maxX + 8,
            y: 14,
            width: max(80, closeButton.frame.minX - arrowView.frame.maxX - 14),
            height: 18
        )

        let cardH: CGFloat = 46
        rowCard.frame = NSRect(x: pad, y: 44, width: w - pad * 2, height: cardH)
        let cw = rowCard.bounds.width
        appIconView.frame = NSRect(x: 10, y: (cardH - 26) / 2, width: 26, height: 26)

        var rightEdge = cw - 10
        if !doneButton.isHidden {
            doneButton.frame.origin = NSPoint(x: rightEdge - doneButton.frame.width, y: (cardH - doneButton.frame.height) / 2)
            rightEdge = doneButton.frame.minX - 10
        } else {
            statusLabel.sizeToFit()
            let lw = ceil(statusLabel.frame.width)
            statusLabel.frame = NSRect(x: rightEdge - lw, y: (cardH - 16) / 2, width: lw, height: 16)
            rightEdge = statusLabel.frame.minX - 6
            if !statusIcon.isHidden {
                statusIcon.frame = NSRect(x: rightEdge - 16, y: (cardH - 16) / 2, width: 16, height: 16)
                rightEdge = statusIcon.frame.minX - 8
            }
        }

        let textX = appIconView.frame.maxX + 10
        let textW = max(60, rightEdge - textX)
        appNameLabel.frame = NSRect(x: textX, y: 7, width: textW, height: 17)
        paneLabel.frame = NSRect(x: textX, y: 24, width: textW, height: 15)
    }

    private static func loadTwinIcon() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }

    /// Opens macOS System Settings to this permission's pane and docks the
    /// companion panel directly underneath it.
    public func show(openSystemSettings: Bool = true) {
        dismissed = false
        openedAt = Date()
        sawSystemSettings = false

        // Dismiss any older companion panel so only one sits under System Settings
        DistributedNotificationCenter.default().postNotificationName(
            Self.dismissNotification,
            object: instanceID,
            userInfo: nil,
            deliverImmediately: true
        )

        if openSystemSettings {
            NSWorkspace.shared.open(permission.settingsURL)
        }

        reposition(animated: false)
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
            panel.animator().alphaValue = 1
        }
        startArrowPulse()
        startTimers()
    }

    private func startArrowPulse() {
        let bounce = CABasicAnimation(keyPath: "transform.translation.y")
        bounce.fromValue = 0
        bounce.toValue = -3
        bounce.duration = 0.75
        bounce.autoreverses = true
        bounce.repeatCount = .infinity
        bounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        arrowView.layer?.add(bounce, forKey: "arrowPulse")
    }

    private func startTimers() {
        stopTimers()
        let track = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            self?.tickTrack()
        }
        RunLoop.main.add(track, forMode: .common)
        trackTimer = track

        if permission.supportsLiveCheck {
            let poll = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
                self?.tickPermission()
            }
            RunLoop.main.add(poll, forMode: .common)
            pollTimer = poll
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.dismiss()
                return nil
            }
            return event
        }
    }

    private func stopTimers() {
        trackTimer?.invalidate()
        trackTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func tickTrack() {
        guard !dismissed else { return }
        if let settingsRect = Self.findSystemSettingsWindowFrame() {
            sawSystemSettings = true
            reposition(settingsRect: settingsRect, animated: false)
        } else if !testMode && sawSystemSettings {
            dismiss()
        } else if !testMode && Date().timeIntervalSince(openedAt) > 12 {
            // System Settings never appeared (closed before first sample)
            dismiss()
        }
    }

    private func tickPermission() {
        guard !dismissed, !grantedShown else { return }
        let granted: Bool
        switch permission {
        case .downloads:
            granted = PermissionStateStore.probeDownloadsAccess()
        case .camera:
            granted = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        case .localNetwork:
            granted = false
        }
        if granted {
            showGrantedAndDismiss()
        }
    }

    private func showGrantedAndDismiss() {
        grantedShown = true
        pollTimer?.invalidate()
        pollTimer = nil
        let green = NSColor(srgbRed: 61 / 255, green: 220 / 255, blue: 132 / 255, alpha: 1)
        arrowView.layer?.removeAnimation(forKey: "arrowPulse")
        arrowView.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Allowed")
        arrowView.contentTintColor = green
        statusIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Allowed")
        statusIcon.contentTintColor = green
        statusIcon.isHidden = false
        statusLabel.stringValue = "Allowed"
        statusLabel.textColor = green
        statusLabel.isHidden = false
        doneButton.isHidden = true
        layoutContent()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.dismiss()
        }
    }

    private func reposition(settingsRect: NSRect? = nil, animated: Bool) {
        let found = settingsRect ?? Self.findSystemSettingsWindowFrame()
        let screen = found.flatMap { rect in
            NSScreen.screens.first { $0.frame.intersects(rect) }
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let target = PermissionGuideLayout.panelFrame(settingsFrame: found, visibleFrame: visible)
        if panel.frame != target {
            panel.setFrame(target, display: true, animate: animated)
            content.frame = NSRect(origin: .zero, size: target.size)
            layoutContent()
        }
    }

    @objc private func handleExternalDismiss(_ note: Notification) {
        if let sender = note.object as? String, sender == instanceID { return }
        dismiss()
    }

    public func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        stopTimers()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.panel.orderOut(nil)
            self.onDismiss?()
        })
    }

    /// Finds macOS System Settings' main window frame in AppKit screen coordinates.
    static func findSystemSettingsWindowFrame() -> NSRect? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900
        let settingsPID = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .first?.processIdentifier

        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for entry in list {
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let pid = (entry[kCGWindowOwnerPID as String] as? pid_t) ?? -1
            let isSettings = (settingsPID != nil && pid == settingsPID)
                || owner == "System Settings"
                || owner == "System Preferences"
            guard isSettings,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 400, cgRect.height >= 200 else {
                continue
            }
            return PermissionGuideLayout.appKitRect(fromCGRect: cgRect, primaryScreenHeight: primaryHeight)
        }
        return nil
    }
}

/// Standalone app delegate used when `Twin Mirror.app` is launched with
/// `--permission-guide <downloads|local-network|camera>`.
public final class PermissionGuideDelegate: NSObject, NSApplicationDelegate {
    private let permission: TwinPermission
    private let forceSettings: Bool
    private var guide: PermissionGuidePanel?

    public init(permission: TwinPermission, forceSettings: Bool = false) {
        self.permission = permission
        self.forceSettings = forceSettings
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // For Downloads and Camera, try the native one-time system dialog first
        // unless the caller asked to jump straight to System Settings.
        if !forceSettings {
            switch permission {
            case .downloads:
                if PermissionStateStore.probeDownloadsAccess() {
                    NSApp.terminate(nil)
                    return
                }
            case .camera:
                let status = AVCaptureDevice.authorizationStatus(for: .video)
                if status == .authorized {
                    NSApp.terminate(nil)
                    return
                }
                if status == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        DispatchQueue.main.async {
                            if granted {
                                NSApp.terminate(nil)
                            } else {
                                self.presentGuide()
                            }
                        }
                    }
                    return
                }
            case .localNetwork:
                break
            }
        }
        presentGuide()
    }

    private func presentGuide() {
        let panel = PermissionGuidePanel(permission: permission)
        panel.onDismiss = { NSApp.terminate(nil) }
        guide = panel
        panel.show(openSystemSettings: true)
    }
}

private final class GuideRowCard: FlippedView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class GuideCloseButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()
    private var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        icon.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        icon.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        icon.contentTintColor = .secondaryLabelColor
        addSubview(icon)
        toolTip = "Dismiss"
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: (bounds.width - 12) / 2, y: (bounds.height - 12) / 2, width: 12, height: 12)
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
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.14 : 0).cgColor
    }
}

private final class GuideActionButton: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var hovered = false
    private var pressed = false

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        label.stringValue = title
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .labelColor
        label.sizeToFit()
        let w = ceil(label.frame.width) + 20
        let h: CGFloat = 26
        setFrameSize(NSSize(width: w, height: h))
        label.frame = NSRect(x: 10, y: (h - label.frame.height) / 2, width: ceil(label.frame.width), height: label.frame.height)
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
        let alpha: CGFloat = pressed ? 0.24 : hovered ? 0.17 : 0.11
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}
