import AppKit

/// Capture for one mirror window: the capture bar under its phones, the
/// Capture menu with its shortcuts, and the socket `twin shot` and `twin
/// record` use
final class WindowCapture: NSObject, NSMenuItemValidation {
    let capturer = Capturer()
    let sessionStore = AgentSessionStore()
    private let watcher: ScreenWatcher
    private let bar: CaptureBar
    private let server: CaptureServer

    /// `sources` are the phones shown, left to right; `frames` their frames
    /// in the window with their titles
    init(window: NSWindow, sources: @escaping () -> [CapturedPhone],
         gapRatio: @escaping () -> CGFloat, cornerRatio: @escaping () -> CGFloat) {
        capturer.sources = sources
        capturer.gapRatio = gapRatio
        capturer.cornerRatio = cornerRatio
        watcher = ScreenWatcher(sources: sources, store: sessionStore)
        bar = CaptureBar(window: window, capturer: capturer)
        bar.panes = { sources().map { ($0.side, $0.view.frame, $0.title, $0.cornerRatio == 0.5) } }
        bar.views = { sources().map { ($0.side, $0.view) } }
        var handler: ((String, @escaping (String) -> Void) -> Void)?
        server = CaptureServer { line, reply in handler?(line, reply) }
        super.init()
        handler = { [weak self] line, reply in
            guard let self else { return reply("error the window is closing") }
            if CaptureBar.testing, line.hasPrefix("ui ") {
                return reply(self.bar.test(line.split(separator: " ").dropFirst().map(String.init)))
            }
            if AgentInputController.handle(line, phones: sources(), store: self.sessionStore, reply: reply) {
                return
            }
            CaptureServer.handle(line, capturer: self.capturer, reply: reply)
        }
        server.start()
        watcher.start()
        addMenu()
    }

    /// Records a direct user action on one of the window's mirrored devices
    func recordHumanAction(device: String, title: String, kind: String, extra: [String: Any] = [:]) {
        sessionStore.recordAction(actor: .human, device: device, title: title, kind: kind, extra: extra)
    }

    /// Saves a recording in progress, stops watching and closes the socket
    func quit() {
        watcher.stop()
        capturer.finishBeforeQuit()
        server.stop()
    }

    private func addMenu() {
        guard let main = NSApp.mainMenu else { return }
        let menu = NSMenu(title: "Capture")
        func add(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            menu.addItem(item)
        }
        add("Take Screenshot", #selector(screenshot), "s")
        add("Start Recording", #selector(record), "r")
        add("Pause Recording", #selector(pause), "r", [.command, .option])
        menu.addItem(.separator())
        add("Show Captures", #selector(showCaptures), "c", [.command, .shift])
        add("Capture Settings…", #selector(showSettings), "")
        menu.addItem(.separator())
        for (title, target) in [("Both Phones", CaptureTarget.both), ("Android Phone", .android), ("iPhone", .iphone)] {
            let item = NSMenuItem(title: title, action: #selector(chooseTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = target.rawValue
            menu.addItem(item)
        }
        let item = NSMenuItem(title: "Capture", action: nil, keyEquivalent: "")
        item.submenu = menu
        // After the Device menu
        main.insertItem(item, at: min(2, main.numberOfItems))
    }

    @objc private func screenshot() { bar.takeScreenshot() }
    @objc private func record() { bar.toggleRecording() }
    @objc private func pause() { capturer.togglePause() }
    @objc private func showCaptures() { bar.showCaptures() }
    @objc private func showSettings() { bar.showSettings() }

    @objc private func chooseTarget(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let target = CaptureTarget(argument: raw) else { return }
        bar.choose(target)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let shown = capturer.sources().map(\.side)
        switch item.action {
        case #selector(record):
            item.title = capturer.isRecording ? "Stop Recording" : "Start Recording"
            return !shown.isEmpty
        case #selector(pause):
            item.title = capturer.isPaused ? "Resume Recording" : "Pause Recording"
            return capturer.isRecording
        case #selector(screenshot):
            return !shown.isEmpty
        case #selector(chooseTarget(_:)):
            guard let raw = item.representedObject as? String, let target = CaptureTarget(argument: raw) else { return false }
            item.state = capturer.target == target ? .on : .off
            return !capturer.isRecording && !target.sides(from: shown).isEmpty && (target == .both || shown.count > 1)
        default:
            return true
        }
    }
}
