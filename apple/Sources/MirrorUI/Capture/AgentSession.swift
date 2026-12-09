import AppKit
import CoreImage
import DMBCore
import Foundation

/// Who performed an input action on a mirrored device
enum TraceActor: String {
    case human
    case agent
}

/// Pure visual change + settle state machine per mirrored pane.
/// Tracks low-res luma diffs so continuous animations emit periodic checkpoints
/// and transitions emit once the screen settles.
struct ScreenChangeDetector {
    let changeThreshold: Double
    let settleInterval: TimeInterval
    let maxAnimationInterval: TimeInterval
    let isWatch: Bool

    private(set) var lastSample: [UInt8]?
    private var lastCommitted: [UInt8]?
    private var dirtySince: TimeInterval?
    private var lastChangedAt: TimeInterval?
    private var peakDiff: Double = 0

    init(changeThreshold: Double = 0.012, settleInterval: TimeInterval = 0.45,
         maxAnimationInterval: TimeInterval = 3.0, isWatch: Bool = false) {
        self.changeThreshold = changeThreshold
        self.settleInterval = settleInterval
        self.maxAnimationInterval = maxAnimationInterval
        self.isWatch = isWatch
    }

    /// Computes mean absolute luma diff on a top-down 16×16 grid while ignoring
    /// tiny clock/battery ticks in the top status strip (phones) or top-center
    /// clock pill (watches). Broad top banners (OS notifications) still trigger.
    static func meanAbsoluteDiff(_ a: [UInt8], _ b: [UInt8], isWatch: Bool = false) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        guard count == 256 else {
            var sum = 0
            for i in 0..<count { sum += abs(Int(a[i]) - Int(b[i])) }
            return Double(sum) / (Double(count) * 255.0)
        }

        if isWatch {
            // Mask top-center watch clock pill (rows 0..1, cols 4..11) when nothing else changed
            var bodySum = 0
            var bodyCount = 0
            var totalSum = 0
            for idx in 0..<256 {
                let row = idx / 16
                let col = idx % 16
                let d = abs(Int(a[idx]) - Int(b[idx]))
                totalSum += d
                let inClockPill = row <= 1 && col >= 4 && col <= 11
                if !inClockPill {
                    bodySum += d
                    bodyCount += 1
                }
            }
            let bodyDiff = Double(bodySum) / (Double(bodyCount) * 255.0)
            if bodyDiff < 0.006 {
                return bodyDiff
            }
            return Double(totalSum) / (256.0 * 255.0)
        }

        // Phone: ignore row 0 (top status bar clock/battery/signal ticks) unless
        // a broad banner/overlay changed at least 6 cells across row 0.
        var row0Changed = 0
        var row0Sum = 0
        var bodySum = 0
        for idx in 0..<256 {
            let d = abs(Int(a[idx]) - Int(b[idx]))
            if idx < 16 {
                row0Sum += d
                if d >= 12 { row0Changed += 1 }
            } else {
                bodySum += d
            }
        }
        if row0Changed >= 6 {
            return Double(row0Sum + bodySum) / (256.0 * 255.0)
        }
        return Double(bodySum) / (240.0 * 255.0)
    }

    /// Feeds a new downsampled luma buffer at `now`.
    /// Returns the diff magnitude (0...1) when the screen has changed and settled
    /// (or hit `maxAnimationInterval`), else `nil`.
    mutating func observe(_ sample: [UInt8], at now: TimeInterval) -> Double? {
        guard let prev = lastSample, prev.count == sample.count else {
            lastSample = sample
            lastCommitted = sample
            return nil
        }
        let stepDiff = Self.meanAbsoluteDiff(prev, sample, isWatch: isWatch)
        lastSample = sample

        if stepDiff >= changeThreshold {
            if dirtySince == nil { dirtySince = now }
            lastChangedAt = now
            let committedDiff = lastCommitted.map { Self.meanAbsoluteDiff($0, sample, isWatch: isWatch) } ?? stepDiff
            peakDiff = max(peakDiff, max(stepDiff, committedDiff))
            if let since = dirtySince, now - since >= maxAnimationInterval {
                return commit(sample)
            }
            return nil
        }

        guard let changedAt = lastChangedAt else { return nil }
        if now - changedAt >= settleInterval {
            // Confirm it actually differs from the last committed frame (ignores brief blink-back)
            let committedDiff = lastCommitted.map { Self.meanAbsoluteDiff($0, sample, isWatch: isWatch) } ?? peakDiff
            if committedDiff >= changeThreshold * 0.5 || peakDiff >= changeThreshold * 2 {
                return commit(sample)
            }
            dirtySince = nil
            lastChangedAt = nil
            peakDiff = 0
        }
        return nil
    }

    private mutating func commit(_ sample: [UInt8]) -> Double {
        let diff = max(peakDiff, lastCommitted.map { Self.meanAbsoluteDiff($0, sample, isWatch: isWatch) } ?? peakDiff)
        lastCommitted = sample
        dirtySince = nil
        lastChangedAt = nil
        peakDiff = 0
        return diff
    }
}

/// Manages `~/.local/state/twin/sessions/`:
/// - `live/` is always active when no named QA session is open (rolling screens)
/// - `current` symlink points to an explicit named session started via `twin session start`
/// - `events.jsonl` holds chronological human/agent actions and screen-change events
final class AgentSessionStore {
    let root: URL
    private let queue = DispatchQueue(label: "twin.agent.session", qos: .utility)
    private let maxLiveScreens = 40
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let screenStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH-mm-ss.SSS"
        return f
    }()

    init(root: URL = AgentSessionStore.defaultRoot) {
        self.root = root
    }

    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/twin/sessions", isDirectory: true)
    }

    var liveDirectory: URL { root.appendingPathComponent("live", isDirectory: true) }
    var currentLink: URL { root.appendingPathComponent("current") }

    /// The active session directory: resolved `current` symlink if valid, else `live/`
    func activeDirectory() -> (id: String, url: URL, isNamed: Bool) {
        let fm = FileManager.default
        if let dest = try? fm.destinationOfSymbolicLink(atPath: currentLink.path) {
            let resolved = dest.hasPrefix("/")
                ? URL(fileURLWithPath: dest, isDirectory: true)
                : root.appendingPathComponent(dest, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                return (resolved.lastPathComponent, resolved, true)
            }
        }
        return ("live", liveDirectory, false)
    }

    /// Ensures `<dir>` and `<dir>/screens` + `<dir>/logs` exist with owner-only permissions
    private func ensureLayout(_ dir: URL) {
        let fm = FileManager.default
        for sub in [root, dir, dir.appendingPathComponent("screens", isDirectory: true),
                    dir.appendingPathComponent("logs", isDirectory: true)] {
            if !fm.fileExists(atPath: sub.path) {
                try? fm.createDirectory(at: sub, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            }
        }
    }

    /// Appends one structured JSON event to the active session's `events.jsonl`
    func appendEvent(_ fields: [String: Any]) {
        let now = Date()
        var payload = fields
        payload["ts"] = iso.string(from: now)
        payload["unix"] = (now.timeIntervalSince1970 * 1000).rounded() / 1000
        queue.async { [weak self] in
            guard let self else { return }
            let (_, dir, _) = self.activeDirectory()
            self.ensureLayout(dir)
            let file = dir.appendingPathComponent("events.jsonl")
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }
            var line = data
            line.append(0x0A)
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: line,
                                               attributes: [.posixPermissions: 0o600])
            } else if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            }
        }
    }

    /// Records a human or agent input action on a mirrored device
    func recordAction(actor: TraceActor, device: String, title: String, kind: String, extra: [String: Any] = [:]) {
        var event: [String: Any] = [
            "type": "action",
            "actor": actor.rawValue,
            "device": device,
            "title": title,
            "kind": kind,
        ]
        for (k, v) in extra { event[k] = v }
        appendEvent(event)
    }

    /// Saves a settled screenshot for `device` and appends a `screen_changed` event
    func recordScreenChange(device: String, title: String, diff: Double, pngData: Data) {
        let now = Date()
        let stamp = screenStamp.string(from: now)
        let safeDevice = device.replacingOccurrences(of: "/", with: "-")
        queue.async { [weak self] in
            guard let self else { return }
            let (_, dir, isNamed) = self.activeDirectory()
            self.ensureLayout(dir)
            let screensDir = dir.appendingPathComponent("screens", isDirectory: true)
            let file = screensDir.appendingPathComponent("\(stamp)-\(safeDevice).png")
            let latest = screensDir.appendingPathComponent("latest-\(safeDevice).png")
            do {
                try pngData.write(to: file, options: .atomic)
                try pngData.write(to: latest, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: latest.path)
                if !isNamed {
                    self.pruneLiveScreens(in: screensDir)
                }
            } catch {
                return
            }
            let event: [String: Any] = [
                "ts": self.iso.string(from: now),
                "unix": (now.timeIntervalSince1970 * 1000).rounded() / 1000,
                "type": "screen_changed",
                "device": device,
                "title": title,
                "diff": (diff * 1000).rounded() / 1000,
                "screenshot": file.path,
                "latest": latest.path,
            ]
            let eventsFile = dir.appendingPathComponent("events.jsonl")
            if let data = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) {
                var line = data
                line.append(0x0A)
                if !FileManager.default.fileExists(atPath: eventsFile.path) {
                    FileManager.default.createFile(atPath: eventsFile.path, contents: line,
                                                   attributes: [.posixPermissions: 0o600])
                } else if let handle = try? FileHandle(forWritingTo: eventsFile) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: line)
                }
            }
        }
    }

    /// Saves a baseline screenshot for `device` (`baseline-<device>.png` and `latest-<device>.png`)
    /// without emitting a synthetic `screen_changed` event (called on `twin session start`).
    func saveBaseline(device: String, pngData: Data) {
        let safeDevice = device.replacingOccurrences(of: "/", with: "-")
        queue.async { [weak self] in
            guard let self else { return }
            let (_, dir, _) = self.activeDirectory()
            self.ensureLayout(dir)
            let screensDir = dir.appendingPathComponent("screens", isDirectory: true)
            let baseline = screensDir.appendingPathComponent("baseline-\(safeDevice).png")
            let latest = screensDir.appendingPathComponent("latest-\(safeDevice).png")
            do {
                try pngData.write(to: baseline, options: .atomic)
                try pngData.write(to: latest, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: baseline.path)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: latest.path)
            } catch {
                return
            }
        }
    }

    /// Blocks until queued writes flush (for tests)
    func flushForTesting() { queue.sync {} }

    private func pruneLiveScreens(in screensDir: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: screensDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let snapshots = items.filter { $0.pathExtension == "png" && !$0.lastPathComponent.hasPrefix("latest-") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        for stale in snapshots.dropFirst(maxLiveScreens) {
            try? fm.removeItem(at: stale)
        }
    }
}

/// Watches mirrored panes at ~4 Hz with a 16×16 luma diff and emits settled screenshots
final class ScreenWatcher {
    private let sources: () -> [CapturedPhone]
    private let store: AgentSessionStore
    private let queue = DispatchQueue(label: "twin.screen.watcher", qos: .utility)
    private let context = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceGray(),
                                              .cacheIntermediates: false])
    private let srgbContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  .cacheIntermediates: false])
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private let gray = CGColorSpaceCreateDeviceGray()
    private var detectors: [String: ScreenChangeDetector] = [:]
    private var timer: DispatchSourceTimer?

    init(sources: @escaping () -> [CapturedPhone], store: AgentSessionStore) {
        self.sources = sources
        self.store = store
    }

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.25, leeway: .milliseconds(40))
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func poll() {
        // Snapshot the current panes on main thread without blocking if busy
        var snapshot: [CapturedPhone] = []
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            snapshot = self.sources()
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 0.2) == .success, !snapshot.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for phone in snapshot {
            guard let image = phone.view.displayedImage() else { continue }
            guard let luma = downsampleLuma16(image) else { continue }
            let key = phone.deviceKey
            var detector = detectors[key] ?? ScreenChangeDetector(isWatch: phone.isWatch)
            if let diff = detector.observe(luma, at: now) {
                if let png = srgbContext.pngRepresentation(of: image, format: .RGBA8, colorSpace: srgb) {
                    store.recordScreenChange(device: key, title: phone.title, diff: diff, pngData: png)
                }
            }
            detectors[key] = detector
        }
    }

    /// Downsamples `image` to a top-down 16×16 luma grid where row 0 is the top of the screen
    static func downsampleTopDownLuma16(_ image: CIImage, context: CIContext, colorSpace: CGColorSpace) -> [UInt8]? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        // CIContext.render(_:toBitmap:) writes row 0 from bounds.maxY (top of the screen)
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: 16.0 / extent.width, y: 16.0 / extent.height))
        var pixels = [UInt8](repeating: 0, count: 16 * 16)
        pixels.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            context.render(scaled, toBitmap: ptr, rowBytes: 16,
                           bounds: CGRect(x: 0, y: 0, width: 16, height: 16),
                           format: .L8, colorSpace: colorSpace)
        }
        return pixels
    }

    private func downsampleLuma16(_ image: CIImage) -> [UInt8]? {
        Self.downsampleTopDownLuma16(image, context: context, colorSpace: gray)
    }
}

/// Executes agent input commands against live mirrored panes and records them
enum AgentInputController {
    /// Resolves a target string (`android`, `pixel`, `iphone`, `watch`, or title/id) to one pane
    static func resolve(_ selector: String, from phones: [CapturedPhone]) -> CapturedPhone? {
        let s = selector.lowercased()
        if s == "auto" || s == "default" || s == "first" {
            return phones.count == 1 ? phones[0] : nil
        }
        if s == "watch" {
            return phones.first { $0.isWatch }
        }
        if s == "android" || s == "pixel" {
            return phones.first { $0.side == .android && !$0.isWatch } ?? phones.first { $0.side == .android }
        }
        if s == "iphone" || s == "ios" {
            return phones.first { $0.side == .iphone && !$0.isWatch } ?? phones.first { $0.side == .iphone }
        }
        return phones.first {
            $0.deviceId?.lowercased() == s || $0.title.lowercased() == s
        }
    }

    /// Converts either normalized `0...1` coordinates or pixel coordinates (`> 1`) into normalized `0...1`
    static func normalize(x: Double, y: Double, screenSize: CGSize?) -> CGPoint {
        var nx = x
        var ny = y
        if (x > 1.0 || y > 1.0), let size = screenSize, size.width > 0, size.height > 0 {
            nx = x / Double(size.width)
            ny = y / Double(size.height)
        }
        return CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
    }

    /// Handles agent socket commands; returns `nil` if the command is not an agent command
    static func handle(_ line: String, phones: [CapturedPhone], store: AgentSessionStore,
                       reply: @escaping (String) -> Void) -> Bool {
        let words = line.split(separator: " ").map(String.init)
        guard let cmd = words.first?.lowercased() else { return false }

        switch cmd {
        case "info":
            let active = store.activeDirectory()
            let list: [[String: Any]] = phones.map { phone in
                let size = phone.view.displayedImage()?.extent.size
                var item: [String: Any] = [
                    "side": phone.side == .android ? "android" : "iphone",
                    "kind": phone.deviceKey,
                    "title": phone.title,
                    "isWatch": phone.isWatch,
                ]
                if let id = phone.deviceId { item["id"] = id }
                if let size, size.width > 0, size.height > 0 {
                    item["width"] = Int(size.width.rounded())
                    item["height"] = Int(size.height.rounded())
                }
                return item
            }
            let obj: [String: Any] = [
                "pid": Int(getpid()),
                "session": active.id,
                "sessionPath": active.url.path,
                "namedSession": active.isNamed,
                "inputAllowed": AgentUI.inputAllowedOnDisk(),
                "devices": list,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
               let json = String(data: data, encoding: .utf8) {
                reply("ok \(json)")
            } else {
                reply("error could not encode info")
            }
            return true

        case "snapshot":
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CIContext(options: [.workingColorSpace: srgb, .cacheIntermediates: false])
            var saved = 0
            for phone in phones {
                guard let image = phone.view.displayedImage(),
                      let png = ctx.pngRepresentation(of: image, format: .RGBA8, colorSpace: srgb) else { continue }
                store.saveBaseline(device: phone.deviceKey, pngData: png)
                saved += 1
            }
            store.flushForTesting()
            reply("ok \(saved)")
            return true

        case "tap":
            guard AgentUI.inputAllowedOnDisk() else {
                reply("error Agent control is turned off in Twin Settings (enable \"Agents control devices\")")
                return true
            }
            guard words.count >= 4, let rawX = Double(words[2]), let rawY = Double(words[3]) else {
                reply("error use tap <device> <x> <y> [holdMs]")
                return true
            }
            guard let phone = resolve(words[1], from: phones) else {
                reply("error device '\(words[1])' is not open in this Twin Mirror window")
                return true
            }
            guard let sink = phone.view.input else {
                reply("error \(phone.title) does not accept input right now")
                return true
            }
            let size = phone.view.displayedImage()?.extent.size
            let point = normalize(x: rawX, y: rawY, screenSize: size)
            let holdMs = min(max(words.count >= 5 ? (Int(words[4]) ?? 45) : 45, 20), 5000)
            phone.view.setTouch(point, down: true)
            phone.view.showAgentTouch(at: point)
            sink.touch(.down, at: point)
            var extra: [String: Any] = [
                "x": (Double(point.x) * 1000).rounded() / 1000,
                "y": (Double(point.y) * 1000).rounded() / 1000,
                "holdMs": holdMs,
            ]
            if let size {
                extra["px"] = Int((point.x * size.width).rounded())
                extra["py"] = Int((point.y * size.height).rounded())
            }
            store.recordAction(actor: .agent, device: phone.deviceKey, title: phone.title, kind: "tap", extra: extra)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(holdMs)) {
                sink.touch(.up, at: point)
                phone.view.setTouch(point, down: false)
                reply("ok tapped \(phone.deviceKey) at \(String(format: "%.3f,%.3f", point.x, point.y))")
            }
            return true

        case "swipe":
            guard AgentUI.inputAllowedOnDisk() else {
                reply("error Agent control is turned off in Twin Settings (enable \"Agents control devices\")")
                return true
            }
            guard words.count >= 6,
                  let x1 = Double(words[2]), let y1 = Double(words[3]),
                  let x2 = Double(words[4]), let y2 = Double(words[5]) else {
                reply("error use swipe <device> <x1> <y1> <x2> <y2> [durationMs]")
                return true
            }
            guard let phone = resolve(words[1], from: phones) else {
                reply("error device '\(words[1])' is not open in this Twin Mirror window")
                return true
            }
            guard let sink = phone.view.input else {
                reply("error \(phone.title) does not accept input right now")
                return true
            }
            let size = phone.view.displayedImage()?.extent.size
            let start = normalize(x: x1, y: y1, screenSize: size)
            let end = normalize(x: x2, y: y2, screenSize: size)
            let durationMs = min(max(words.count >= 7 ? (Int(words[6]) ?? 320) : 320, 60), 3000)
            let steps = max(6, durationMs / 16)
            phone.view.showAgentSwipe(from: start, to: end, duration: Double(durationMs) / 1000.0)
            phone.view.setTouch(start, down: true)
            sink.touch(.down, at: start)
            store.recordAction(actor: .agent, device: phone.deviceKey, title: phone.title, kind: "swipe", extra: [
                "x1": (Double(start.x) * 1000).rounded() / 1000,
                "y1": (Double(start.y) * 1000).rounded() / 1000,
                "x2": (Double(end.x) * 1000).rounded() / 1000,
                "y2": (Double(end.y) * 1000).rounded() / 1000,
                "durationMs": durationMs,
            ])
            for step in 1...steps {
                let frac = CGFloat(step) / CGFloat(steps)
                let p = CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac)
                let delayMs = (durationMs * step) / steps
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
                    if step < steps {
                        phone.view.setTouch(p, down: true)
                        sink.touch(.move, at: p)
                    } else {
                        sink.touch(.move, at: end)
                        sink.touch(.up, at: end)
                        phone.view.setTouch(end, down: false)
                        reply("ok swiped \(phone.deviceKey)")
                    }
                }
            }
            return true

        case "type":
            guard AgentUI.inputAllowedOnDisk() else {
                reply("error Agent control is turned off in Twin Settings (enable \"Agents control devices\")")
                return true
            }
            guard words.count >= 3,
                  let data = Data(base64Encoded: words[2]),
                  let text = String(data: data, encoding: .utf8) else {
                reply("error use type <device> <base64-text>")
                return true
            }
            guard let phone = resolve(words[1], from: phones) else {
                reply("error device '\(words[1])' is not open in this Twin Mirror window")
                return true
            }
            guard let sink = phone.view.input else {
                reply("error \(phone.title) does not accept input right now")
                return true
            }
            sink.type(text)
            store.recordAction(actor: .agent, device: phone.deviceKey, title: phone.title, kind: "type",
                               extra: ["length": text.count, "text": text])
            reply("ok typed \(text.count) chars on \(phone.deviceKey)")
            return true

        case "key":
            guard AgentUI.inputAllowedOnDisk() else {
                reply("error Agent control is turned off in Twin Settings (enable \"Agents control devices\")")
                return true
            }
            guard words.count >= 3 else {
                reply("error use key <device> <enter|backspace|delete|tab|escape|up|down|left|right>")
                return true
            }
            guard let phone = resolve(words[1], from: phones) else {
                reply("error device '\(words[1])' is not open in this Twin Mirror window")
                return true
            }
            guard let sink = phone.view.input else {
                reply("error \(phone.title) does not accept input right now")
                return true
            }
            let keyName = words[2].lowercased()
            switch keyName {
            case "enter", "return": sink.type("\n")
            case "backspace": sink.type("\u{8}")
            case "delete": sink.type("\u{7F}")
            case "tab": sink.type("\t")
            case "escape", "esc": sink.key(0x29)
            case "right": sink.key(0x4F)
            case "left": sink.key(0x50)
            case "down": sink.key(0x51)
            case "up": sink.key(0x52)
            default:
                reply("error unknown key '\(keyName)': use enter, backspace, delete, tab, escape, up, down, left or right")
                return true
            }
            store.recordAction(actor: .agent, device: phone.deviceKey, title: phone.title, kind: "key",
                               extra: ["key": keyName])
            reply("ok sent key \(keyName) to \(phone.deviceKey)")
            return true

        case "button":
            guard AgentUI.inputAllowedOnDisk() else {
                reply("error Agent control is turned off in Twin Settings (enable \"Agents control devices\")")
                return true
            }
            guard words.count >= 3 else {
                reply("error use button <device> <home|back|lock>")
                return true
            }
            guard let phone = resolve(words[1], from: phones) else {
                reply("error device '\(words[1])' is not open in this Twin Mirror window")
                return true
            }
            guard let sink = phone.view.input else {
                reply("error \(phone.title) does not accept input right now")
                return true
            }
            let btn = words[2].lowercased()
            guard ["home", "back", "lock"].contains(btn) else {
                reply("error unknown button '\(btn)': use home, back or lock")
                return true
            }
            sink.button(btn)
            store.recordAction(actor: .agent, device: phone.deviceKey, title: phone.title, kind: "button",
                               extra: ["button": btn])
            reply("ok pressed \(btn) on \(phone.deviceKey)")
            return true

        default:
            return false
        }
    }
}
