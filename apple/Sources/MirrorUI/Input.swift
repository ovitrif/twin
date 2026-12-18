import AppKit
import DMBCore

enum TouchPhase: String { case down, move, up }

/// Where the window's input goes. Points run from 0 to 1 across the phone's
/// screen, top-left origin.
protocol InputSink: AnyObject {
    var onError: ((String) -> Void)? { get set }
    func touch(_ phase: TouchPhase, at point: CGPoint)
    func scroll(at point: CGPoint, by delta: CGVector)
    func type(_ text: String)
    /// A key with no character, as a HID keyboard usage
    func key(_ usage: Int)
    func button(_ name: String)
    /// ⌘V, ⌘C and ⌘X
    func clipboard(_ command: ClipboardCommand)
}

enum ClipboardCommand { case paste, copy, cut }

extension InputSink {
    /// An iPhone's clipboard is out of reach, so ⌘V types the Mac's text
    /// where the focus is; ⌘C and ⌘X do nothing
    func clipboard(_ command: ClipboardCommand) {
        guard command == .paste, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        type(typeable(text))
    }
}

/// Clipboard text as the phone gets it typed: Mac and Windows line ends
/// become one newline, and at most 2,000 characters, since touch waits
/// while dmb-hid types
func typeable(_ text: String) -> String {
    let limit = 2_000
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return String(lines.prefix(limit))
}

/// Live touch through `dmb-hid` and the CoreDevice HID service (iOS 27 and
/// later): every pointer move reaches the phone as it happens. A session that
/// drops, as when the phone replugs, starts again by itself.
final class HIDInput: InputSink {
    var onError: ((String) -> Void)?
    var onReady: (() -> Void)?
    private let helper: URL
    private let udid: String
    private var process: Process?
    private var stdin = Pipe()
    private var stopping = false
    private var scrollPoint: CGPoint?
    private var scrollPending = CGVector.zero
    private var scrollTimer: Timer?

    /// With video, dmb-hid also streams the screen (the Device Hub stream,
    /// which keeps the phone's real status bar): H.265 access units arrive
    /// on `onVideoFrame`, off the main thread, after `onScreenSize`
    let video: Bool
    var onVideoFrame: ((Data) -> Void)?
    var onScreenSize: ((CGSize) -> Void)?
    /// The session ended before it worked, as on a phone before iOS 27
    var onFailed: (() -> Void)?
    /// The phone refused the session until it is unlocked; it retries
    var onLocked: (() -> Void)?
    /// The phone is not visible on USB yet (unplugged or waiting for macOS USB approval); it retries
    var onWaitingForUSB: (() -> Void)?
    /// An active session dropped (phone unplugged or tunnel ended); fires once until ready again
    var onDisconnected: (() -> Void)?
    /// Runs right before a fresh `dmb-hid` process launches, so the video assembler can drop old parameter sets
    var onWillStart: (() -> Void)?
    /// Internal stream-layer hook fired alongside `onReady`, so `DeviceHubSource` never clobbers `onReady`
    var onStreamReady: (() -> Void)?
    /// Fired when input is sent to the phone (`true` for swipes/scrolls/keys/buttons, `false` for a single tap)
    var onInputActivity: ((Bool) -> Void)?
    private var touchMoved = false
    /// Tries left while the phone has not listed its display service yet
    private var displayRetries = 0
    private var everReady = false
    private var disconnected = false
    private var restarting = false
    private var lastRestart = Date.distantPast
    private var lastError = ""

    init(helper: URL, udid: String, video: Bool = false) {
        self.helper = helper
        self.udid = udid
        self.video = video
    }

    func start() throws {
        lastError = ""
        let process = Process()
        process.executableURL = helper
        process.arguments = video ? [udid, "--video"] : [udid]
        let stdin = Pipe()
        process.standardInput = stdin
        let text = Pipe()
        let lines: (String) -> Void = { [weak self] line in
            DispatchQueue.main.async {
                guard let self else { return }
                if line == "ready" {
                    self.everReady = true
                    self.disconnected = false
                    self.onStreamReady?()
                    self.onReady?()
                } else if line.hasPrefix("screen "), case let parts = line.split(separator: " "), parts.count == 3,
                          let w = Double(parts[1]), let h = Double(parts[2]) {
                    self.onScreenSize?(CGSize(width: w, height: h))
                } else {
                    self.lastError = line
                    self.onError?(line)
                }
            }
        }
        var buffer = LineBuffer()
        text.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            // At EOF the handler would run again at once, forever
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            for line in buffer.append(data) { lines(line) }
        }
        if video {
            process.standardError = text
            let frames = Pipe()
            process.standardOutput = frames
            var units = Data()
            frames.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                units.append(data)
                // Each access unit: a 4-byte big-endian length, then the unit
                while units.count >= 4 {
                    let length = units.prefix(4).reduce(0) { $0 << 8 | Int($1) }
                    guard units.count >= 4 + length else { break }
                    let unit = units.subdata(in: units.startIndex + 4..<units.startIndex + 4 + length)
                    units.removeSubrange(units.startIndex..<units.startIndex + 4 + length)
                    self?.onVideoFrame?(unit)
                }
            }
        } else {
            process.standardOutput = text
        }
        process.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async {
                guard let self, !self.stopping, self.process === ended else { return }
                let intentionalRestart = self.restarting
                if self.everReady && !intentionalRestart && !self.disconnected {
                    self.disconnected = true
                    self.onDisconnected?()
                }
                let delay: TimeInterval = intentionalRestart ? 0.3 : 1
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.stopping, self.process === ended else { return }
                    if !self.everReady && !intentionalRestart {
                        switch Self.startupAction(forError: self.lastError, displayRetries: self.displayRetries) {
                        case .locked:
                            self.onLocked?()
                            self.retry()
                        case .waitingForUSB:
                            self.onWaitingForUSB?()
                            self.retry()
                        case .retryDisplayService:
                            self.displayRetries += 1
                            self.retry()
                        case .retryTransient:
                            self.retry()
                        case .fallback:
                            self.onFailed?()
                        }
                        return
                    }
                    self.restarting = false
                    if !intentionalRestart {
                        switch Self.startupAction(forError: self.lastError, displayRetries: 0) {
                        case .locked:
                            self.onLocked?()
                            self.retry()
                            return
                        case .waitingForUSB:
                            self.onWaitingForUSB?()
                            self.retry()
                            return
                        default:
                            break
                        }
                        self.onError?("input session ended (\(ended.terminationStatus)), reconnecting")
                    }
                    try? self.start()
                }
            }
        }
        onWillStart?()
        try process.run()
        self.process = process
        self.stdin = stdin
    }

    /// Cleanly stops the current `dmb-hid` process and lets `terminationHandler`
    /// start a fresh session (at most once every 5 s), recovering from a stalled video stream
    func restart(reason: String = "video decode stalled") {
        guard !stopping, !restarting, Date().timeIntervalSince(lastRestart) >= 5 else { return }
        lastRestart = Date()
        restarting = true
        onError?("\(reason), restarting iPhone session")
        guard let current = process, current.isRunning else {
            restarting = false
            try? start()
            return
        }
        let writeEnd = stdin.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writeEnd.close()
            let deadline = Date().addingTimeInterval(0.5)
            while current.isRunning && Date() < deadline { usleep(20_000) }
            if current.isRunning { current.terminate() }
        }
    }

    enum StartupAction: Equatable {
        case locked
        case waitingForUSB
        case retryDisplayService
        case retryTransient
        case fallback
    }

    /// Classifies a pre-`ready` `dmb-hid` exit so transient USB/tunnel/unlock
    /// drops retry Device Hub instead of permanently falling back to QuickTime capture.
    static func startupAction(forError error: String, displayRetries: Int) -> StartupAction {
        if error.contains("PasswordProtected") {
            return .locked
        }
        if error.contains("on USB:") || error.contains("usbmuxd:") {
            return .waitingForUSB
        }
        let isTransientIO = error.contains("timed out")
            || error.contains("Socket(")
            || error.contains("BrokenPipe")
            || error.contains("UnexpectedEof")
            || error.contains("ConnectionReset")
            || error.contains("ConnectionAborted")
            || error.contains("remote server connection closed")
        if isTransientIO {
            return .retryTransient
        }
        if error.contains("no display service") || error.contains("ServiceNotFound") {
            // A phone just plugged in lists its display service a few seconds
            // late; only one that never lists it has no Device Hub (before iOS 27).
            return displayRetries < 10 ? .retryDisplayService : .fallback
        }
        return .fallback
    }

    /// Starts again in 2 s, unless the window closed meanwhile
    private func retry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.stopping else { return }
            try? self.start()
        }
    }

    private var lastKeyframeRequest = Date.distantPast

    /// Asks dmb-hid for a key frame after a decode failure; every frame
    /// fails until one arrives, so at most one request per half second
    func requestKeyframe() {
        guard Date().timeIntervalSince(lastKeyframeRequest) >= 0.5 else { return }
        lastKeyframeRequest = Date()
        send(["keyframe": true])
    }

    /// Closing stdin lets dmb-hid end the media stream, which the phone needs
    /// to accept the next session; terminate only if it hangs
    func stop() {
        stopping = true
        guard let process, process.isRunning else { return }
        try? stdin.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate() }
    }

    private func send(_ command: [String: Any]) {
        guard process?.isRunning == true, let data = try? JSONSerialization.data(withJSONObject: command) else { return }
        // dmb-hid can exit between the check and the write; the throwing
        // write reports that instead of raising an exception that ends the app
        try? stdin.fileHandleForWriting.write(contentsOf: data + Data("\n".utf8))
    }

    func touch(_ phase: TouchPhase, at point: CGPoint) {
        // A press lifts a scroll's finger first, so the scroll's pause never
        // lifts the press
        if phase == .down {
            touchMoved = false
            endScroll()
        } else if phase == .move {
            touchMoved = true
        }
        sendTouch(phase, at: point)
        if phase == .up {
            let moved = touchMoved
            touchMoved = false
            if process?.isRunning == true { onInputActivity?(moved) }
        }
    }

    private func sendTouch(_ phase: TouchPhase, at point: CGPoint) {
        if phase != .move {
            onError?(String(format: "touch %@ at %.3f, %.3f", phase.rawValue, point.x, point.y))
        }
        send(["touch": phase.rawValue, "x": point.x, "y": point.y])
    }

    /// A scroll is a finger that lands where the pointer is, follows the
    /// scroll and lifts once it pauses. It lands only once the scroll has
    /// travelled 1.5% of the screen, so a nudge never reads as a tap.
    func scroll(at point: CGPoint, by delta: CGVector) {
        scrollTimer?.invalidate()
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            self?.endScroll()
        }
        if scrollPoint == nil {
            scrollPending.dx += delta.dx
            scrollPending.dy += delta.dy
            guard hypot(scrollPending.dx, scrollPending.dy) >= 0.015 else { return }
            scrollPoint = point
            sendTouch(.down, at: point)
            if process?.isRunning == true { onInputActivity?(true) }
            moveScroll(by: scrollPending)
            scrollPending = .zero
        } else {
            moveScroll(by: delta)
        }
    }

    /// Lifts the scroll's finger, if it is down
    private func endScroll() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        scrollPending = .zero
        guard let p = scrollPoint else { return }
        scrollPoint = nil
        sendTouch(.up, at: p)
    }

    private func moveScroll(by delta: CGVector) {
        guard var p = scrollPoint else { return }
        p.x = min(max(p.x + delta.dx, 0), 1)
        p.y = min(max(p.y + delta.dy, 0), 1)
        scrollPoint = p
        sendTouch(.move, at: p)
    }

    func type(_ text: String) {
        send(["text": text])
        if process?.isRunning == true { onInputActivity?(true) }
    }
    func key(_ usage: Int) {
        send(["key": usage])
        if process?.isRunning == true { onInputActivity?(true) }
    }
    func button(_ name: String) {
        send(["button": name])
        if process?.isRunning == true { onInputActivity?(true) }
    }
}

/// WebDriverAgent, for phones before iOS 27: each touch goes as one gesture
/// once the pointer is released, one request at a time and in order.
final class WDAInput: InputSink {
    var onError: ((String) -> Void)?
    private let client: WDAClient
    private var queue: [() async throws -> Void] = []
    private var busy = false
    private var start: TimeInterval = 0
    private var points: [CGPoint] = []
    private var times: [TimeInterval] = []
    private var scrollStart: CGPoint?
    private var scrollTotal = CGVector.zero
    private var scrollTimer: Timer?
    private var typed = ""
    private var typeTimer: Timer?

    init(client: WDAClient) {
        self.client = client
        enqueue { try await client.connect() }
    }

    private var size: CGSize { client.screenSize ?? CGSize(width: 1, height: 1) }

    private func phonePoint(_ p: CGPoint) -> CGPoint {
        Screen.devicePoint(CGPoint(x: p.x * size.width, y: p.y * size.height), view: size, device: size)
    }

    func touch(_ phase: TouchPhase, at point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        switch phase {
        case .down:
            start = now
            points = [phonePoint(point)]
            times = [0]
        case .move:
            points.append(phonePoint(point))
            times.append(now - start)
        case .up:
            points.append(phonePoint(point))
            times.append(now - start)
            let gesture = Gesture(points: points, times: times)
            enqueue { try await self.client.perform(gesture) }
        }
    }

    /// A scroll becomes one swipe once it pauses, as long as the scroll and
    /// starting where the pointer was
    func scroll(at point: CGPoint, by delta: CGVector) {
        if scrollStart == nil { scrollStart = point }
        scrollTotal.dx += delta.dx
        scrollTotal.dy += delta.dy
        scrollTimer?.invalidate()
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self, let start = self.scrollStart else { return }
            let total = self.scrollTotal
            self.scrollStart = nil
            self.scrollTotal = .zero
            let end = CGPoint(x: min(max(start.x + total.dx, 0), 1), y: min(max(start.y + total.dy, 0), 1))
            let gesture = Gesture(points: [self.phonePoint(start), self.phonePoint(end)], times: [0, 0.25])
            self.enqueue { try await self.client.perform(gesture) }
        }
    }

    /// Typing in a burst goes as one request
    func type(_ text: String) {
        typed += text
        typeTimer?.invalidate()
        typeTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: false) { [weak self] _ in
            guard let self, !self.typed.isEmpty else { return }
            let text = self.typed
            self.typed = ""
            self.enqueue { try await self.client.type(text) }
        }
    }

    func key(_ usage: Int) {}

    func button(_ name: String) {
        guard name == "home" else { return }
        enqueue { try await self.client.home() }
    }

    private func enqueue(_ work: @escaping () async throws -> Void) {
        queue.append(work)
        drain()
    }

    private func drain() {
        guard !busy, !queue.isEmpty else { return }
        busy = true
        let work = queue.removeFirst()
        Task { @MainActor in
            do { try await work() } catch { self.onError?("\(error)") }
            self.busy = false
            self.drain()
        }
    }
}
