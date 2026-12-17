import AppKit
import AVFoundation
import CoreImage

/// A phone or watch the window shows, for capturing or controlling it
struct CapturedPhone {
    var side: PairSide
    var view: MirrorView
    var title: String
    var scale: CGFloat = 1
    var cornerRatio: CGFloat? = nil
    /// ADB serial or iPhone UDID when known
    var deviceId: String? = nil

    var isWatch: Bool { cornerRatio == 0.5 }
    /// Stable device key used in CLI commands and session traces (`android`, `iphone`, `watch`)
    var deviceKey: String { isWatch ? "watch" : (side == .android ? "android" : "iphone") }
}

/// A capture just saved
struct SavedCapture {
    enum Kind { case screenshot, recording }
    var url: URL
    var kind: Kind
    var target: CaptureTarget
    /// Seconds, for a recording
    var duration: TimeInterval = 0
    var thumbnail: NSImage?
}

/// Captures grouped into a relative day section (`Today`, `Yesterday`, `2 days ago`, `Last week`, …)
struct CaptureDaySection: Equatable {
    let id: String
    let title: String
    let isToday: Bool
    let urls: [URL]
}

/// Persists capture file paths the user archived/hid from Recent captures without
/// deleting the underlying files on disk.
final class CaptureArchiveStore {
    private let defaults: UserDefaults
    private let key = "archivedCapturePaths"
    private let maxEntries = 500
    private var orderedPaths: [String]
    private(set) var archivedPaths: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: key) ?? []
        self.orderedPaths = saved
        self.archivedPaths = Set(saved)
    }

    func contains(_ url: URL) -> Bool {
        archivedPaths.contains(url.standardizedFileURL.path)
    }

    func archive(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !archivedPaths.contains(path) else { return }
        orderedPaths.append(path)
        if orderedPaths.count > maxEntries {
            let overflow = orderedPaths.count - maxEntries
            let dropped = orderedPaths.prefix(overflow)
            orderedPaths.removeFirst(overflow)
            for item in dropped { archivedPaths.remove(item) }
        }
        archivedPaths.insert(path)
        defaults.set(orderedPaths, forKey: key)
    }
}

/// Takes screenshots and records the window's phones. Call it from the main
/// thread; frames are composed and encoded on its own queue.
final class Capturer {
    var settings = CaptureSettings.load() { didSet { settings.save() } }
    let archiveStore = CaptureArchiveStore()
    /// What the bar's Shot and Record take
    var target: CaptureTarget = .both { didSet { if oldValue != target { onChange?() } } }

    /// The phones the window shows now, left to right
    var sources: () -> [CapturedPhone] = { [] }
    /// The window's gap over its phones' long side, and its corner rounding
    var gapRatio: () -> CGFloat = { 12.0 / 900 }
    var cornerRatio: () -> CGFloat = { 0.14 }

    /// State changed (recording, paused, target, captures): update the bar. Main thread.
    var onChange: (() -> Void)?
    /// A capture was saved. Main thread.
    var onSaved: ((SavedCapture) -> Void)?
    /// A capture failed, with why. Main thread.
    var onError: ((String) -> Void)?

    private let renderer = CaptureRenderer()
    private let queue = DispatchQueue(label: "twin.capture", qos: .userInitiated)
    private var recording: Recording?
    /// Captures saved since Captures was last opened
    private(set) var unseen = 0

    private final class Recording {
        let recorder: CaptureRecorder
        let target: CaptureTarget
        let sides: [PairSide]
        var timer: DispatchSourceTimer?
        /// Keeps macOS App Nap from throttling the capture timer while Twin is inactive
        private var activity: NSObjectProtocol?
        /// The last composed frame, for the saved thumbnail; capture queue only
        var lastFrame: CIImage?
        /// Each phone's last screen, shown when a frame does not come
        var lastScreens: [PairSide: CIImage] = [:]
        var paused = false
        init(recorder: CaptureRecorder, target: CaptureTarget, sides: [PairSide]) {
            self.recorder = recorder
            self.target = target
            self.sides = sides
            self.activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Twin screen recording"
            )
        }
        func endActivity() {
            if let token = activity {
                activity = nil
                ProcessInfo.processInfo.endActivity(token)
            }
        }
        deinit { endActivity() }
    }

    var isRecording: Bool { recording != nil }
    var isPaused: Bool { recording?.paused == true }
    var recordingTarget: CaptureTarget? { recording?.target }

    /// Seconds recorded, pauses left out
    var elapsed: TimeInterval {
        guard let recording else { return 0 }
        return queue.sync { recording.recorder.elapsed() }
    }

    /// The phones `target` takes from those shown, or why it cannot
    private func pick(_ target: CaptureTarget) throws -> [CapturedPhone] {
        let shown = sources()
        let sides = target.sides(from: shown.map(\.side))
        guard !shown.isEmpty else { throw CaptureError.noPhone("No phone is showing") }
        guard !sides.isEmpty else {
            throw CaptureError.noPhone(target == .android ? "No Android phone in this window" : "No iPhone in this window")
        }
        return shown.filter { sides.contains($0.side) }
    }

    /// The name a capture of `phones` goes by: the phone's own when it is one
    private func named(_ target: CaptureTarget, _ phones: [CapturedPhone]) -> CaptureTarget {
        guard phones.count == 1 else { return target }
        return phones[0].side == .android ? .android : .iphone
    }

    private func style(for count: Int, recording: Bool) -> CaptureRenderer.Style {
        var style = CaptureRenderer.Style()
        style.gapRatio = gapRatio()
        style.framed = settings.framed
        // Two phones look as the window shows them; one phone is its own screen
        style.cornerRatio = (count > 1 || settings.framed) ? cornerRatio() : 0
        style.showTouches = recording && settings.showTouches
        style.background = recording ? .black : nil
        return style
    }

    // MARK: Screenshots

    /// Saves a PNG of `target` (the bar's target by default) and returns its file
    @discardableResult
    func screenshot(_ target: CaptureTarget? = nil) throws -> URL {
        let chosen = try pick(target ?? self.target)
        let target = named(target ?? self.target, chosen)
        let panes = chosen.compactMap { source in
            source.view.displayedImage().map {
                CapturePane(side: source.side, image: $0, scale: source.scale, cornerRatio: source.cornerRatio)
            }
        }
        guard panes.count == chosen.count, let image = renderer.compose(panes, style: style(for: panes.count, recording: false)),
              let png = renderer.png(image) else { throw CaptureError.noFrames }
        let folder = settings.dayFolder()
        let url: URL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = CaptureNames.file(in: folder, target: target, ext: "png")
            try png.write(to: url, options: .atomic)
            Self.recordDownloadsIfApplicable(folder, granted: true)
        } catch {
            if PermissionStateStore.isPermissionDenied(error) {
                Self.recordDownloadsIfApplicable(folder, granted: false)
            }
            throw error
        }
        saved(SavedCapture(url: url, kind: .screenshot, target: target, thumbnail: thumbnail(image)))
        return url
    }

    private func thumbnail(_ image: CIImage) -> NSImage? {
        let extent = image.extent
        guard extent.width > 0 else { return nil }
        let scale = min(1, 320 / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return renderer.cgImage(small).map { NSImage(cgImage: $0, size: NSSize(width: $0.width / 2, height: $0.height / 2)) }
    }

    private func saved(_ capture: SavedCapture) {
        unseen += 1
        onSaved?(capture)
        onChange?()
    }

    // MARK: Recording

    /// Starts recording `target` (the bar's target by default)
    func startRecording(_ target: CaptureTarget? = nil) throws {
        if let recording { throw CaptureError.busy("Already recording \(recording.target.rawValue)") }
        let requested = target ?? self.target
        let chosen = try pick(requested)
        let target = named(requested, chosen)
        let screens = chosen.compactMap { $0.view.displayedImage() }
        guard screens.count == chosen.count else { throw CaptureError.noFrames }
        let panes = zip(chosen, screens).map {
            CapturePane(side: $0.side, image: $1, scale: $0.scale, cornerRatio: $0.cornerRatio)
        }
        guard let first = renderer.compose(panes, style: style(for: panes.count, recording: true)) else {
            throw CaptureError.noFrames
        }
        let size = videoSize(for: first.extent.size)
        let folder = settings.dayFolder()
        let url: URL
        let recorder: CaptureRecorder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = CaptureNames.file(in: folder, target: target, ext: "mp4")
            recorder = try CaptureRecorder(url: url, size: size, fps: settings.fps)
            Self.recordDownloadsIfApplicable(folder, granted: true)
        } catch {
            if PermissionStateStore.isPermissionDenied(error) {
                Self.recordDownloadsIfApplicable(folder, granted: false)
            }
            throw error
        }
        let recording = Recording(recorder: recorder, target: target, sides: chosen.map(\.side))
        self.recording = recording
        let sourcesBySide = Dictionary(chosen.map { ($0.side, $0) }, uniquingKeysWith: { a, _ in a })
        let style = self.style(for: panes.count, recording: true)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / Double(settings.fps), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self, weak recording] in
            guard let self, let recording else { return }
            self.frame(recording, sources: sourcesBySide, style: style)
        }
        recording.timer = timer
        timer.resume()
        // The bar's target follows what `twin record` asked for
        requested == self.target ? onChange?() : (self.target = requested)
    }

    /// One frame: each device's screen now, composed as the window shows them
    private func frame(_ recording: Recording, sources: [PairSide: CapturedPhone], style: CaptureRenderer.Style) {
        guard !recording.recorder.isPaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var panes: [CapturePane] = []
        for side in recording.sides {
            guard let source = sources[side] else { continue }
            let view = source.view
            let screen = view.displayedImage() ?? recording.lastScreens[side]
            guard let screen else { continue }
            recording.lastScreens[side] = screen
            var pane = CapturePane(side: side, image: screen, scale: source.scale, cornerRatio: source.cornerRatio)
            if let touch = view.touch {
                // A press shows fully; a release fades over a third of a second
                let strength = touch.down ? 1 : max(0, 1 - (now - touch.at) / 0.33)
                if strength > 0 {
                    pane.touch = touch.point
                    pane.touchStrength = strength
                }
            }
            panes.append(pane)
        }
        guard !panes.isEmpty, let image = renderer.compose(panes, style: style) else { return }
        recording.lastFrame = image
        recording.recorder.append(now: now) { buffer in renderer.render(image, into: buffer) }
    }

    func togglePause() {
        guard let recording else { return }
        recording.paused.toggle()
        let paused = recording.paused
        queue.async { paused ? recording.recorder.pause() : recording.recorder.resume() }
        onChange?()
    }

    /// Stops and saves the recording; `done` gets its file or why it failed, on the main thread
    func stopRecording(_ done: ((Result<URL, Error>) -> Void)? = nil) {
        guard let recording else {
            done?(.failure(CaptureError.notRecording))
            return
        }
        self.recording = nil
        recording.timer?.cancel()
        onChange?()
        queue.async { [weak self] in
            let duration = recording.recorder.elapsed()
            let thumb = recording.lastFrame.flatMap { self?.thumbnail($0) }
            recording.recorder.finish { result in
                recording.endActivity()
                DispatchQueue.main.async {
                    switch result {
                    case .success(let url):
                        self?.saved(SavedCapture(url: url, kind: .recording, target: recording.target,
                                                 duration: duration, thumbnail: thumb))
                    case .failure(let error):
                        self?.onError?(error.localizedDescription)
                    }
                    done?(result)
                }
            }
        }
    }

    /// Saves a recording still running when the app quits, waiting up to 10 s
    func finishBeforeQuit() {
        guard let recording else { return }
        self.recording = nil
        recording.timer?.cancel()
        let finished = DispatchSemaphore(value: 0)
        queue.async {
            recording.recorder.finish { _ in
                recording.endActivity()
                finished.signal()
            }
        }
        _ = finished.wait(timeout: .now() + 10)
    }

    // MARK: Captures

    /// Captures in the folder, newest first
    func recent(limit: Int = 8) -> [URL] {
        Self.captures(in: settings.folder, limit: limit)
    }

    func recentStatus(limit: Int = 8) -> (urls: [URL], permissionDenied: Bool) {
        let result = Self.capturesStatus(in: settings.folder, limit: limit)
        if result.permissionDenied {
            Self.recordDownloadsIfApplicable(settings.folder, granted: false)
        } else if FileManager.default.fileExists(atPath: settings.folder.path) {
            Self.recordDownloadsIfApplicable(settings.folder, granted: true)
        }
        return result
    }

    func recentGrouped(limit: Int = 40, now: Date = Date()) -> (sections: [CaptureDaySection], permissionDenied: Bool) {
        let result = Self.groupedCaptures(
            in: settings.folder,
            ignored: archiveStore.archivedPaths,
            limit: limit,
            now: now
        )
        if result.permissionDenied {
            Self.recordDownloadsIfApplicable(settings.folder, granted: false)
        } else if FileManager.default.fileExists(atPath: settings.folder.path) {
            Self.recordDownloadsIfApplicable(settings.folder, granted: true)
        }
        return result
    }

    func archiveCapture(_ url: URL) {
        archiveStore.archive(url)
    }

    private static func parseDayFolder(_ name: String, calendar: Calendar) -> Date? {
        let parts = name.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    static func dayBucket(for date: Date, relativeTo now: Date, calendar: Calendar = .current) -> (id: String, title: String, isToday: Bool) {
        let startItem = calendar.startOfDay(for: date)
        let startNow = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: startItem, to: startNow).day ?? 0
        switch days {
        case ...0: return ("today", "Today", true)
        case 1: return ("yesterday", "Yesterday", false)
        case 2...6: return ("days-\(days)", "\(days) days ago", false)
        case 7...13: return ("last-week", "Last week", false)
        case 14...20: return ("weeks-2", "2 weeks ago", false)
        case 21...29: return ("weeks-3", "3 weeks ago", false)
        default: return ("older", "Older", false)
        }
    }

    static func groupedCaptures(
        in folder: URL,
        ignored: Set<String> = [],
        limit: Int = 40,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (sections: [CaptureDaySection], permissionDenied: Bool) {
        let fm = FileManager.default
        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        } catch {
            return ([], PermissionStateStore.isPermissionDenied(error))
        }
        let days = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        var items: [(url: URL, modDate: Date, dayDate: Date)] = []
        for dayDir in days.prefix(30) {
            let folderDay = Self.parseDayFolder(dayDir.lastPathComponent, calendar: calendar)
            let children = (try? fm.contentsOfDirectory(at: dayDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for item in children where ["png", "mp4"].contains(item.pathExtension.lowercased()) {
                if ignored.contains(item.standardizedFileURL.path) { continue }
                let mod = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                items.append((item, mod, folderDay ?? mod))
            }
            if items.count >= limit * 2 { break }
        }

        items.sort {
            if $0.dayDate != $1.dayDate { return $0.dayDate > $1.dayDate }
            return $0.modDate > $1.modDate
        }

        var sections: [CaptureDaySection] = []
        var bucketIndex: [String: Int] = [:]
        for entry in items.prefix(limit) {
            let bucket = dayBucket(for: entry.dayDate, relativeTo: now, calendar: calendar)
            if let idx = bucketIndex[bucket.id] {
                let existing = sections[idx]
                sections[idx] = CaptureDaySection(
                    id: existing.id,
                    title: existing.title,
                    isToday: existing.isToday,
                    urls: existing.urls + [entry.url]
                )
            } else {
                bucketIndex[bucket.id] = sections.count
                sections.append(CaptureDaySection(
                    id: bucket.id,
                    title: bucket.title,
                    isToday: bucket.isToday,
                    urls: [entry.url]
                ))
            }
        }
        return (sections, false)
    }

    private static func recordDownloadsIfApplicable(_ folder: URL, granted: Bool) {
        let downloads = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true).standardizedFileURL.path
        let target = folder.standardizedFileURL.path
        if target == downloads || target.hasPrefix(downloads + "/") {
            PermissionStateStore.recordDownloadsAccess(granted: granted)
        }
    }

    static func captures(in folder: URL, limit: Int) -> [URL] {
        capturesStatus(in: folder, limit: limit).urls
    }

    static func capturesStatus(in folder: URL, limit: Int) -> (urls: [URL], permissionDenied: Bool) {
        let fm = FileManager.default
        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        } catch {
            return ([], PermissionStateStore.isPermissionDenied(error))
        }
        let days = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var files: [(URL, Date)] = []
        for day in days.prefix(7) {
            let items = (try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for item in items where ["png", "mp4"].contains(item.pathExtension.lowercased()) {
                let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                files.append((item, date))
            }
            if files.count >= limit * 3 { break }
        }
        return (files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0), false)
    }

    func markSeen() {
        guard unseen > 0 else { return }
        unseen = 0
        onChange?()
    }
}
