import AppKit
import AVFoundation
import CoreImage
import DMBCore

/// Tracks decode-failure recovery for a video layer: after a failure or a
/// required flush, non-sync P-frames are dropped until a keyframe arrives so
/// they cannot immediately re-fail the decoder; if recovery stalls past
/// `stallTimeout`, the caller is asked to restart the session.
struct DecodeRecovery {
    struct Action: Equatable {
        var flush = false
        var enqueue = true
        var requestKeyframe = false
        var logError: String?
        var restartSession = false
    }

    let stallTimeout: TimeInterval
    private(set) var waitingForKeyframe = false
    private(set) var stuckSince: TimeInterval?

    init(stallTimeout: TimeInterval = 5) {
        self.stallTimeout = stallTimeout
    }

    mutating func reset() {
        waitingForKeyframe = false
        stuckSince = nil
    }

    mutating func step(isSync: Bool, needsFlush: Bool, error: String?, now: TimeInterval) -> Action {
        if needsFlush {
            var action = Action(flush: true, enqueue: false, requestKeyframe: !isSync)
            if stuckSince == nil {
                stuckSince = now
                action.logError = error ?? "decode failed"
            }
            if isSync {
                // Keep `stuckSince` until the next frame proves this keyframe decoded cleanly
                waitingForKeyframe = false
                action.enqueue = true
            } else {
                waitingForKeyframe = true
                if let since = stuckSince, now - since >= stallTimeout {
                    action.restartSession = true
                    stuckSince = now
                }
            }
            return action
        }

        if waitingForKeyframe {
            if isSync {
                waitingForKeyframe = false
                return Action(flush: false, enqueue: true)
            }
            var action = Action(flush: false, enqueue: false, requestKeyframe: true)
            if let since = stuckSince, now - since >= stallTimeout {
                action.restartSession = true
                stuckSince = now
            }
            return action
        }

        stuckSince = nil
        return Action(flush: false, enqueue: true)
    }

    /// Fires if recovery is still waiting for a keyframe when frames stop arriving
    mutating func checkWatchdog(now: TimeInterval) -> Bool {
        guard waitingForKeyframe, let since = stuckSince, now - since >= stallTimeout else { return false }
        stuckSince = now
        return true
    }
}

/// Shows the phone's screen and turns mouse and keyboard input into touches.
/// While Cmd is held, a press moves the window and nothing reaches the phone.
final class MirrorView: NSView {
    let display = AVSampleBufferDisplayLayer()
    private let status = NSTextField(labelWithString: "")
    weak var input: InputSink?
    /// Fired when the user directly interacts with this mirrored pane (kind, metadata)
    var onHumanAction: ((String, [String: Any]) -> Void)?
    private var pressed = false
    private var pressStartPoint: CGPoint?
    private var pressStartTime: TimeInterval = 0
    private var lastScrollTraceTime: TimeInterval = 0
    private var commandPress = false
    private let decodeLock = NSLock()
    private var decodeRecovery = DecodeRecovery()
    private var stallTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        display.videoGravity = .resizeAspectFill  // the window keeps the video's aspect; fill hides rounding slivers
        display.frame = bounds
        display.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(display)


        status.textColor = .secondaryLabelColor
        status.alignment = .center
        status.maximumNumberOfLines = 0
        status.font = .systemFont(ofSize: 13)
        status.translatesAutoresizingMaskIntoConstraints = false
        addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: centerXAnchor),
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { true }

    /// Rounds this phone in a window of several (true circle when radius reaches half the short side)
    var cornerRadius: CGFloat = 0 {
        didSet { applyCornerMask() }
    }

    private func applyCornerMask() {
        layer?.cornerRadius = cornerRadius
        let shortSide = min(bounds.width, bounds.height)
        layer?.cornerCurve = shortSide > 0 && cornerRadius >= shortSide / 2 - 0.5 ? .circular : .continuous
        layer?.masksToBounds = cornerRadius > 0
    }

    /// The screen's size when the video pads it (the Device Hub stream pads
    /// to a multiple of 16 at the right and bottom); the padding is cropped
    var screenSize: CGSize? {
        get { sizes.withLock { screen } }
        set {
            sizes.withLock { screen = newValue }
            needsLayout = true
        }
    }
    /// Frames come on a background queue while the main thread sets the
    /// screen's size, so the sizes below sit behind this lock
    private let sizes = NSLock()
    private var screen: CGSize?
    private var coded = CGSize.zero
    private var waits = false

    /// For a stream that pads the screen: until `screenSize` arrives, frames
    /// show but never size the window to their padded size
    var waitsForScreenSize: Bool {
        get { sizes.withLock { waits } }
        set { sizes.withLock { waits = newValue } }
    }

    /// The decoder failed and was reset; the stream should send a key frame.
    /// Runs on the frame's queue.
    var onDecodeFailure: (() -> Void)?
    /// First error observed when entering a decode-failure episode. Runs on any queue.
    var onDecodeError: ((String) -> Void)?
    /// Decode stayed stuck waiting for a keyframe past the stall timeout; the
    /// session should be restarted. Runs on any queue.
    var onDecodeStall: (() -> Void)?

    /// Whether `buffer` can start decoding right after a flush (a keyframe or uncompressed frame)
    static func isSyncFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false),
              CFArrayGetCount(attachments) > 0 else { return true }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
        guard let value = CFDictionaryGetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque())
        else { return true }
        return !CFEqual(unsafeBitCast(value, to: CFTypeRef.self), kCFBooleanTrue)
    }

    private func armStallWatchdog() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stallTimer == nil else { return }
            let timeout = self.decodeLock.withLock { self.decodeRecovery.stallTimeout }
            self.stallTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.stallTimer = nil
                let stalled = self.decodeLock.withLock {
                    self.decodeRecovery.checkWatchdog(now: ProcessInfo.processInfo.systemUptime)
                }
                if stalled { self.onDecodeStall?() }
            }
        }
    }

    private func disarmStallWatchdog() {
        DispatchQueue.main.async { [weak self] in
            self?.stallTimer?.invalidate()
            self?.stallTimer = nil
        }
    }

    override func layout() {
        super.layout()
        applyCornerMask()
        let (screenSize, codedSize) = sizes.withLock { (screen, coded) }
        guard var screen = screenSize, codedSize.width > 0, screen.width > 0 else {
            display.frame = bounds
            return
        }
        // The stream turns with the phone; the screenshot size does not
        if (codedSize.width > codedSize.height) != (screen.width > screen.height) {
            screen = CGSize(width: screen.height, height: screen.width)
        }
        let width = bounds.width * codedSize.width / screen.width
        let height = bounds.height * codedSize.height / screen.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.frame = CGRect(x: 0, y: display.isGeometryFlipped || layer?.isGeometryFlipped == true ? 0 : bounds.height - height,
                               width: width, height: height)
        CATransaction.commit()
    }

    /// Shows a frame as soon as it arrives and returns the size the window
    /// should take: the screen's, without any padding; nil while that is
    /// not known yet or while waiting for a keyframe after a decode error.
    /// Runs on any queue.
    @discardableResult
    func enqueue(_ buffer: CMSampleBuffer) -> CGSize? {
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = display.sampleBufferRenderer
        let isSync = Self.isSyncFrame(buffer)
        let needsFlush = renderer.status == .failed || renderer.requiresFlushToResumeDecoding
        let errText = renderer.error?.localizedDescription
            ?? (renderer.requiresFlushToResumeDecoding ? "renderer requires flush" : nil)
        let (action, stillWaiting) = decodeLock.withLock { () -> (DecodeRecovery.Action, Bool) in
            let act = decodeRecovery.step(isSync: isSync, needsFlush: needsFlush, error: errText,
                                          now: ProcessInfo.processInfo.systemUptime)
            return (act, decodeRecovery.waitingForKeyframe)
        }
        if let msg = action.logError { onDecodeError?(msg) }
        if action.flush { renderer.flush() }
        if action.requestKeyframe {
            onDecodeFailure?()
            armStallWatchdog()
        } else if !stillWaiting && !needsFlush {
            disarmStallWatchdog()
        }
        if action.restartSession { onDecodeStall?() }
        guard action.enqueue else { return nil }
        renderer.enqueue(buffer)
        guard let format = CMSampleBufferGetFormatDescription(buffer) else { return nil }
        let dims = CMVideoFormatDescriptionGetDimensions(format)
        let size = CGSize(width: CGFloat(dims.width), height: CGFloat(dims.height))
        let (known, changed, waiting) = sizes.withLock { () -> (CGSize?, Bool, Bool) in
            guard let screen, screen.width > 0 else { return (nil, false, waits) }
            defer { coded = size }
            return (screen, coded != size, false)
        }
        guard var screen = known else { return waiting ? nil : size }
        if changed {
            DispatchQueue.main.async {
                // A capture fallback since then shows whole frames again
                guard self.sizes.withLock({ self.coded == size }) else { return }
                self.display.videoGravity = .resize
                self.display.autoresizingMask = []
                self.needsLayout = true
            }
        }
        if (size.width > size.height) != (screen.width > screen.height) {
            screen = CGSize(width: screen.height, height: screen.width)
        }
        return screen
    }

    /// Wipes the last displayed frame to black and resets decode recovery,
    /// so a disconnected or restarting phone never leaves a stale image on screen
    func clear() {
        decodeLock.withLock { decodeRecovery.reset() }
        disarmStallWatchdog()
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// Back to whole, unpadded frames filling the view, for the capture path
    /// after the Device Hub stream failed
    func resetForCapture() {
        sizes.withLock {
            screen = nil
            coded = .zero
            waits = false
        }
        display.videoGravity = .resizeAspectFill
        display.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        needsLayout = true
    }

    /// The frame on screen now, cropped to the phone's screen (no stream
    /// padding), in pixels with its origin at zero; nil before the first frame.
    /// Runs on any queue.
    func displayedImage() -> CIImage? {
        guard #available(macOS 14.4, *),
              let buffer = display.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        guard var screen = sizes.withLock({ screen }), screen.width > 0, screen.height > 0 else { return image }
        let extent = image.extent
        if (extent.width > extent.height) != (screen.width > screen.height) {
            screen = CGSize(width: screen.height, height: screen.width)
        }
        // The stream pads at the right and bottom; Core Image's origin is the bottom left
        let width = min(screen.width, extent.width), height = min(screen.height, extent.height)
        return image.cropped(to: CGRect(x: 0, y: extent.height - height, width: width, height: height))
            .transformed(by: CGAffineTransform(translationX: 0, y: -(extent.height - height)))
    }

    /// Where the pointer touches the phone, 0 to 1 from its top left, for
    /// drawing touches in recordings: `down` while pressed, `at` when it last changed
    struct Touch { var point: CGPoint; var down: Bool; var at: TimeInterval }
    private let touchLock = NSLock()
    private var lastTouch: Touch?
    var touch: Touch? { touchLock.withLock { lastTouch } }

    private func noteTouch(_ event: NSEvent, down: Bool) { setTouch(phonePoint(event), down: down) }

    func setTouch(_ point: CGPoint, down: Bool) {
        let touch = Touch(point: point, down: down, at: ProcessInfo.processInfo.systemUptime)
        touchLock.withLock { lastTouch = touch }
    }

    /// Shows a brief cyan ripple overlay on the pane so the user clearly sees every agent tap
    func showAgentTouch(at point: CGPoint) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let host = self.layer, self.bounds.width > 0, self.bounds.height > 0 else { return }
            let center = CGPoint(x: point.x * self.bounds.width, y: point.y * self.bounds.height)
            let dotSize: CGFloat = 18
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            dot.position = center
            dot.cornerRadius = dotSize / 2
            dot.backgroundColor = NSColor.systemCyan.withAlphaComponent(0.55).cgColor
            dot.borderColor = NSColor.systemCyan.cgColor
            dot.borderWidth = 2.0
            dot.zPosition = 100

            let ring = CALayer()
            ring.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            ring.position = center
            ring.cornerRadius = dotSize / 2
            ring.borderColor = NSColor.systemCyan.withAlphaComponent(0.9).cgColor
            ring.borderWidth = 2.5
            ring.zPosition = 99

            host.addSublayer(ring)
            host.addSublayer(dot)

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 2.6
            let ringFade = CABasicAnimation(keyPath: "opacity")
            ringFade.fromValue = 1.0
            ringFade.toValue = 0.0
            let ringGroup = CAAnimationGroup()
            ringGroup.animations = [scale, ringFade]
            ringGroup.duration = 0.65
            ringGroup.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ringGroup.isRemovedOnCompletion = false
            ringGroup.fillMode = .forwards
            ring.add(ringGroup, forKey: "agentRing")

            let dotFade = CABasicAnimation(keyPath: "opacity")
            dotFade.fromValue = 1.0
            dotFade.toValue = 0.0
            dotFade.beginTime = CACurrentMediaTime() + 0.25
            dotFade.duration = 0.40
            dotFade.isRemovedOnCompletion = false
            dotFade.fillMode = .forwards
            dot.add(dotFade, forKey: "agentDot")

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
                ring.removeFromSuperlayer()
                dot.removeFromSuperlayer()
            }
        }
    }

    /// Shows an animated cyan trail on the pane while an agent swipes
    func showAgentSwipe(from start: CGPoint, to end: CGPoint, duration: TimeInterval) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let host = self.layer, self.bounds.width > 0, self.bounds.height > 0 else { return }
            let p1 = CGPoint(x: start.x * self.bounds.width, y: start.y * self.bounds.height)
            let p2 = CGPoint(x: end.x * self.bounds.width, y: end.y * self.bounds.height)

            let trail = CAShapeLayer()
            let path = CGMutablePath()
            path.move(to: p1)
            path.addLine(to: p2)
            trail.path = path
            trail.strokeColor = NSColor.systemCyan.withAlphaComponent(0.75).cgColor
            trail.lineWidth = 4
            trail.lineCap = .round
            trail.fillColor = nil
            trail.zPosition = 99
            host.addSublayer(trail)

            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
            dot.position = p1
            dot.cornerRadius = 8
            dot.backgroundColor = NSColor.systemCyan.withAlphaComponent(0.7).cgColor
            dot.borderColor = NSColor.white.cgColor
            dot.borderWidth = 1.5
            dot.zPosition = 100
            host.addSublayer(dot)

            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: p1)
            move.toValue = NSValue(point: p2)
            move.duration = max(0.08, duration)
            move.isRemovedOnCompletion = false
            move.fillMode = .forwards
            dot.add(move, forKey: "agentSwipe")

            let fadeDelay = max(0.12, duration)
            for layer in [trail, dot] as [CALayer] {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.beginTime = CACurrentMediaTime() + fadeDelay
                fade.duration = 0.35
                fade.isRemovedOnCompletion = false
                fade.fillMode = .forwards
                layer.add(fade, forKey: "agentSwipeFade")
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + fadeDelay + 0.42) {
                trail.removeFromSuperlayer()
                dot.removeFromSuperlayer()
            }
        }
    }

    /// While the capture bar picks a target, a click here picks this phone:
    /// the pointing hand shows, and a click `intercept` takes does not reach the phone
    var picking = false { didSet { if oldValue != picking { window?.invalidateCursorRects(for: self) } } }
    var intercept: (() -> Bool)?

    func setStatus(_ text: String?) {
        status.stringValue = text ?? ""
        status.isHidden = text == nil
    }

    /// The pointer from 0 to 1 across the phone's screen
    private func phonePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x / max(bounds.width, 1), 0), 1),
                       y: min(max(p.y / max(bounds.height, 1), 0), 1))
    }

    /// A round pointer like iOS's own over the phone, darker while it touches
    static let touchCursor = circleCursor(fill: 0.42)
    static let pressedCursor = circleCursor(fill: 0.62)

    private static func circleCursor(fill: CGFloat) -> NSCursor {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            NSColor(white: 0.5, alpha: fill).setFill()
            circle.fill()
            NSColor(white: 1, alpha: 0.9).setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
            // A faint dark rim keeps it visible on white
            let rim = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            NSColor(white: 0, alpha: 0.22).setStroke()
            rim.lineWidth = 1
            rim.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))
    }

    private var commandHeld = false
    /// The round touch pointer over the phone, or macOS's own (`--cursor system`)
    var touchPointer = true

    private var currentCursor: NSCursor {
        if commandPress { return .closedHand }
        if commandHeld { return .openHand }
        if picking { return .pointingHand }
        guard touchPointer else { return .arrow }
        return pressed ? Self.pressedCursor : Self.touchCursor
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: currentCursor) }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        guard let window, NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            == window.windowNumber else { return }
        currentCursor.set()
    }
    override func mouseMoved(with event: NSEvent) { setCommand(event.modifierFlags.contains(.command)) }
    override func flagsChanged(with event: NSEvent) { setCommand(event.modifierFlags.contains(.command)) }

    private func setCommand(_ held: Bool) {
        commandHeld = held
        window?.invalidateCursorRects(for: self)
        // Only where this window is the one under the pointer: the title bar
        // and other windows over it keep their own cursor
        guard let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)),
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { return }
        currentCursor.set()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            commandPress = true
            currentCursor.set()
            window?.performDrag(with: event)
            commandPress = false
            setCommand(NSEvent.modifierFlags.contains(.command))
            return
        }
        commandPress = false
        if let intercept, intercept() { return }
        pressed = true
        let pt = phonePoint(event)
        pressStartPoint = pt
        pressStartTime = ProcessInfo.processInfo.systemUptime
        window?.makeFirstResponder(self)
        currentCursor.set()
        noteTouch(event, down: true)
        input?.touch(.down, at: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        guard pressed else { return }
        noteTouch(event, down: true)
        input?.touch(.move, at: phonePoint(event))
    }

    override func mouseUp(with event: NSEvent) {
        commandPress = false
        guard pressed else { return }
        pressed = false
        currentCursor.set()
        let end = phonePoint(event)
        noteTouch(event, down: false)
        input?.touch(.up, at: end)
        if let start = pressStartPoint {
            let durationMs = Int(((ProcessInfo.processInfo.systemUptime - pressStartTime) * 1000).rounded())
            let dist = hypot(end.x - start.x, end.y - start.y)
            let screenSize = displayedImage()?.extent.size
            if dist > 0.025 {
                onHumanAction?("swipe", [
                    "x1": (Double(start.x) * 1000).rounded() / 1000,
                    "y1": (Double(start.y) * 1000).rounded() / 1000,
                    "x2": (Double(end.x) * 1000).rounded() / 1000,
                    "y2": (Double(end.y) * 1000).rounded() / 1000,
                    "durationMs": durationMs,
                ])
            } else {
                var extra: [String: Any] = [
                    "x": (Double(end.x) * 1000).rounded() / 1000,
                    "y": (Double(end.y) * 1000).rounded() / 1000,
                    "holdMs": durationMs,
                ]
                if let size = screenSize, size.width > 0, size.height > 0 {
                    extra["px"] = Int((end.x * size.width).rounded())
                    extra["py"] = Int((end.y * size.height).rounded())
                }
                onHumanAction?("tap", extra)
            }
        }
        pressStartPoint = nil
    }

    /// Android's Back, as in scrcpy
    override func rightMouseDown(with event: NSEvent) {
        input?.button("back")
        onHumanAction?("button", ["button": "back"])
    }

    override func scrollWheel(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { return }
        // The finger moves with the content, as macOS already turned the deltas
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let pt = phonePoint(event)
        let dx = event.scrollingDeltaX * scale / max(bounds.width, 1)
        let dy = event.scrollingDeltaY * scale / max(bounds.height, 1)
        input?.scroll(at: pt, by: CGVector(dx: dx, dy: dy))
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastScrollTraceTime >= 0.35 {
            lastScrollTraceTime = now
            onHumanAction?("scroll", [
                "x": (Double(pt.x) * 1000).rounded() / 1000,
                "y": (Double(pt.y) * 1000).rounded() / 1000,
                "dx": (Double(dx) * 1000).rounded() / 1000,
                "dy": (Double(dy) * 1000).rounded() / 1000,
            ])
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, let command = ["v": ClipboardCommand.paste, "c": .copy, "x": .cut][
            event.charactersIgnoringModifiers?.lowercased() ?? ""] {
            input?.clipboard(command)
            let name = command == .paste ? "paste" : (command == .copy ? "copy" : "cut")
            onHumanAction?("clipboard", ["command": name])
            return
        }
        guard !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 51:
            input?.type("\u{8}")    // delete
            onHumanAction?("key", ["key": "backspace"])
        case 117:
            input?.type("\u{7F}")  // forward delete
            onHumanAction?("key", ["key": "delete"])
        case 36, 76:
            input?.type("\n")      // return, enter
            onHumanAction?("key", ["key": "enter"])
        case 48:
            input?.type("\t")
            onHumanAction?("key", ["key": "tab"])
        case 53:
            input?.key(0x29)       // escape
            onHumanAction?("key", ["key": "escape"])
        case 123:
            input?.key(0x50)       // arrows: left, right, down, up
            onHumanAction?("key", ["key": "left"])
        case 124:
            input?.key(0x4F)
            onHumanAction?("key", ["key": "right"])
        case 125:
            input?.key(0x51)
            onHumanAction?("key", ["key": "down"])
        case 126:
            input?.key(0x52)
            onHumanAction?("key", ["key": "up"])
        default:
            if let text = event.characters, !text.isEmpty,
               text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && !(0xF700...0xF8FF).contains($0.value) }) {
                input?.type(text)
                onHumanAction?("type", ["length": text.count, "text": text])
            }
        }
    }
}
