import AppKit

// Building blocks of the capture bar: macOS's own glass, and buttons drawn
// like the title bar's, with a hover fill.

/// macOS 26's Liquid Glass, or the HUD material before it, rounded
/// A plain colour wash over a glass surface that lets clicks through: the
/// glass's own tint and views inside it render as a blurred inset shape
final class TintOverlay: NSView {
    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    var color: NSColor? {
        didSet {
            layer?.backgroundColor = color?.cgColor
            isHidden = color == nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Adaptive tint scrim layered between macOS 26+ Liquid Glass and its controls
/// so popovers, toasts and the capture bar stay legible over bright windows and
/// colorful icons while keeping Liquid Glass's blur and specular rim.
func glassScrimColor(isDark: Bool, reduceTransparency: Bool) -> NSColor {
    let alpha: CGFloat = reduceTransparency ? 0.94 : 0.72
    return isDark
        ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.125, alpha: alpha)
        : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.975, alpha: alpha)
}

final class GlassScrimView: NSView {
    private var observer: NSObjectProtocol?

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        layer?.backgroundColor = glassScrimColor(isDark: isDark, reduceTransparency: reduce).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class GlassContainerView: NSView {
    private let backdrop: NSView
    private let scrim: GlassScrimView
    private let content: NSView
    private let scrimInset: CGFloat = 0.5

    init(backdrop: NSView, scrim: GlassScrimView, content: NSView) {
        self.backdrop = backdrop
        self.scrim = scrim
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(backdrop)
        addSubview(scrim)
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        let inset = min(scrimInset, min(bounds.width, bounds.height) / 4)
        scrim.frame = bounds.insetBy(dx: inset, dy: inset)
        content.frame = bounds
    }
}

func makeGlass(cornerRadius: CGFloat) -> (container: NSView, content: NSView) {
    if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        glass.contentView = NSView()
        let scrim = GlassScrimView(cornerRadius: max(0, cornerRadius - 0.5))
        let content = FlippedView()
        content.autoresizingMask = [.width, .height]
        let container = GlassContainerView(backdrop: glass, scrim: scrim, content: content)
        return (container, content)
    }
    let material = NSVisualEffectView()
    material.material = .hudWindow
    material.blendingMode = .behindWindow
    material.state = .active
    material.wantsLayer = true
    material.layer?.cornerRadius = cornerRadius
    material.layer?.cornerCurve = .continuous
    material.layer?.masksToBounds = true
    let content = FlippedView()
    content.autoresizingMask = [.width, .height]
    material.addSubview(content)
    return (material, content)
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A flat button with an icon, a label and a shortcut hint, filled while
/// hovered, pressed or selected
final class BarButton: NSView {
    var onClick: (() -> Void)?
    var selected = false { didSet { needsDisplay = true; setAccessibilityValue(selected ? "selected" : nil) } }
    /// Target buttons inside the sliding track let the track's pill draw selection
    var suppressSelectionFill = false { didSet { needsDisplay = true } }
    var compact = false { didSet { if oldValue != compact { layoutContent() } } }
    var tint: NSColor? { didSet { icon.contentTintColor = tint ?? .labelColor; label.textColor = tint ?? .labelColor } }
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    let hint = NSTextField(labelWithString: "")
    /// A count shown at the icon's corner, hidden at zero
    var badge = 0 { didSet { badgeLabel.stringValue = "\(badge)"; badgeLabel.isHidden = badge == 0; layoutContent() } }
    private let badgeLabel = NSTextField(labelWithString: "")
    private var hovered = false
    private var pressed = false
    private var lastAlpha: CGFloat = 0
    static let height: CGFloat = 36

    init(symbol: String?, title: String, hint: String = "", tooltip: String? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: 40, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        if let symbol { setSymbol(symbol) }
        icon.contentTintColor = .labelColor
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        label.stringValue = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        self.hint.stringValue = hint
        self.hint.font = .systemFont(ofSize: 11, weight: .medium)
        self.hint.textColor = .secondaryLabelColor
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badgeLabel.wantsLayer = true
        badgeLabel.drawsBackground = false
        badgeLabel.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badgeLabel.layer?.cornerRadius = 8
        badgeLabel.isHidden = true
        for view in [icon, label, self.hint, badgeLabel] { addSubview(view) }
        toolTip = tooltip ?? (hint.isEmpty ? title : "\(title) \(hint)")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tooltip ?? title)
        layoutContent()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSymbol(_ name: String, label accessibility: String? = nil) {
        icon.image = NSImage(systemSymbolName: name, accessibilityDescription: accessibility)
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
    }

    func setTitle(_ title: String) {
        label.stringValue = title
        layoutContent()
    }

    /// Keeps the icon's room when there is no icon, for a view drawn there (Record's dot)
    var iconSlot = false { didSet { layoutContent() } }

    var showsLabel: Bool { !compact && !label.stringValue.isEmpty }

    /// Lays out the content and sizes the button to it
    func layoutContent() {
        let pad: CGFloat = showsLabel ? 10 : 0
        var x = pad
        let iconSize: CGFloat = icon.image == nil && !iconSlot ? 0 : 20
        icon.isHidden = icon.image == nil
        if iconSize > 0 {
            icon.frame = NSRect(x: x, y: (Self.height - iconSize) / 2, width: iconSize, height: iconSize)
            x += iconSize
        }
        label.isHidden = !showsLabel
        if showsLabel {
            label.sizeToFit()
            if iconSize > 0 { x += 6 }
            label.frame = NSRect(x: x, y: (Self.height - label.frame.height) / 2, width: label.frame.width, height: label.frame.height)
            x += label.frame.width
        }
        hint.isHidden = compact || hint.stringValue.isEmpty
        if !hint.isHidden {
            hint.sizeToFit()
            x += 7
            hint.frame = NSRect(x: x, y: (Self.height - hint.frame.height) / 2 + 0.5, width: hint.frame.width, height: hint.frame.height)
            x += hint.frame.width
        }
        if !badgeLabel.isHidden {
            badgeLabel.sizeToFit()
            let width = max(16, badgeLabel.frame.width + 8)
            if showsLabel {
                x += 6
                badgeLabel.frame = NSRect(x: x, y: (Self.height - 16) / 2, width: width, height: 16)
                x += width
            }
        }
        x += pad
        // Icon only: room for a badge on the icon's top right corner
        let badged = !badgeLabel.isHidden && !showsLabel
        let width = max(badged ? 44 : Self.height, x)
        if !showsLabel, iconSize > 0 { icon.frame.origin.x = (width - iconSize) / 2 }
        if badged {
            let badgeWidth = max(16, badgeLabel.frame.width + 8)
            badgeLabel.frame = NSRect(x: min(icon.frame.maxX - 5, width - badgeWidth), y: 1, width: badgeWidth, height: 16)
        }
        setFrameSize(NSSize(width: width, height: Self.height))
        needsDisplay = true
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

    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let alpha: CGFloat = pressed ? 0.22 : (selected && !suppressSelectionFill) ? 0.18 : hovered ? 0.11 : 0
        let target = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        if alpha != lastAlpha, let layer {
            let anim = CABasicAnimation(keyPath: "backgroundColor")
            anim.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
            anim.toValue = target
            anim.duration = pressed ? 0.08 : 0.16
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(anim, forKey: "hoverFill")
            lastAlpha = alpha
        }
        layer?.backgroundColor = target
    }
}

/// Animated pill toggle switch matching Twin's green accent (#3ddc84)
final class ToggleSwitch: NSView {
    var isOn: Bool { didSet { if oldValue != isOn { update(animated: true) } } }
    var onToggle: ((Bool) -> Void)?
    private let knob = CALayer()
    private static let onColor = NSColor(srgbRed: 61 / 255, green: 220 / 255, blue: 132 / 255, alpha: 1)

    init(isOn: Bool, label: String) {
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 22))
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        knob.cornerRadius = 9
        knob.backgroundColor = NSColor.white.cgColor
        knob.shadowColor = NSColor.black.cgColor
        knob.shadowOpacity = 0.32
        knob.shadowRadius = 2
        knob.shadowOffset = CGSize(width: 0, height: -1)
        layer?.addSublayer(knob)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(label)
        update(animated: false)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        isOn.toggle()
        onToggle?(isOn)
    }

    override func accessibilityPerformPress() -> Bool {
        isOn.toggle()
        onToggle?(isOn)
        return true
    }

    func setOn(_ value: Bool, animated: Bool = false) {
        guard value != isOn else { return }
        isOn = value
        if !animated { update(animated: false) }
    }

    private func update(animated: Bool) {
        setAccessibilityValue(isOn ? 1 : 0)
        let bg = (isOn ? Self.onColor : NSColor.labelColor.withAlphaComponent(0.18)).cgColor
        let knobFrame = CGRect(x: isOn ? 18 : 2, y: 2, width: 18, height: 18)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.18)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1))
        layer?.backgroundColor = bg
        knob.frame = knobFrame
        CATransaction.commit()
    }
}

/// Compact segmented selector with a sliding pill (for 60 fps / 30 fps)
final class MiniSegment: NSView {
    var selectedIndex: Int { didSet { if oldValue != selectedIndex { update(animated: true) } } }
    var onSelect: ((Int) -> Void)?
    private let options: [String]
    private var labels: [NSTextField] = []
    private let pill = CALayer()

    init(options: [String], selected: Int) {
        self.options = options
        self.selectedIndex = selected
        super.init(frame: NSRect(x: 0, y: 0, width: 112, height: 24))
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        pill.cornerRadius = 5.5
        pill.cornerCurve = .continuous
        pill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        layer?.addSublayer(pill)
        let itemWidth = (bounds.width - 4) / CGFloat(max(1, options.count))
        for (index, title) in options.enumerated() {
            let field = NSTextField(labelWithString: title)
            field.font = .systemFont(ofSize: 11.5, weight: .semibold)
            field.alignment = .center
            field.frame = NSRect(x: 2 + CGFloat(index) * itemWidth, y: 4, width: itemWidth, height: 16)
            addSubview(field)
            labels.append(field)
        }
        update(animated: false)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt), !options.isEmpty else { return }
        let idx = min(options.count - 1, max(0, Int((pt.x - 2) / ((bounds.width - 4) / CGFloat(options.count)))))
        if idx != selectedIndex {
            selectedIndex = idx
            onSelect?(idx)
        }
    }

    func setSelected(_ index: Int, animated: Bool = false) {
        guard index != selectedIndex else { return }
        selectedIndex = index
        if !animated { update(animated: false) }
    }

    private func update(animated: Bool) {
        let itemWidth = (bounds.width - 4) / CGFloat(max(1, options.count))
        let target = CGRect(x: 2 + CGFloat(selectedIndex) * itemWidth, y: 2, width: itemWidth, height: bounds.height - 4)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1))
        pill.frame = target
        CATransaction.commit()
        for (i, field) in labels.enumerated() {
            field.textColor = i == selectedIndex ? .labelColor : .secondaryLabelColor
        }
    }
}

/// The red dot of Record, and the pulsing dot while recording
final class RecordDot: NSView {
    var color: NSColor = .systemRed { didSet { layer?.backgroundColor = color.cgColor } }
    var pulsing = false { didSet { updatePulse() } }
    /// Paused: steady and faded
    var dimmed = false { didSet { alphaValue = dimmed ? 0.4 : 1 } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.width / 2
        layer?.backgroundColor = color.cgColor
    }

    required init?(coder: NSCoder) { nil }

    private func updatePulse() {
        layer?.removeAnimation(forKey: "pulse")
        guard pulsing else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        layer?.add(pulse, forKey: "pulse")
    }
}

/// `0:42`, or `1:02:03` past an hour
func clock(_ seconds: TimeInterval) -> String {
    let total = Int(seconds.rounded(.down))
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}
