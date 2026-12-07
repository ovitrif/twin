import Foundation

extension Process {
    /// Waits for the process to end, up to `timeout`; then terminates it and,
    /// if it ignores that for `grace`, kills it. False when it had to be ended.
    public func waitUntilExit(timeout: TimeInterval, grace: TimeInterval = 2) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while isRunning && Date() < deadline { usleep(20_000) }
        guard isRunning else { return true }
        terminate()
        let killAt = Date().addingTimeInterval(grace)
        while isRunning && Date() < killAt { usleep(20_000) }
        if isRunning { kill(processIdentifier, SIGKILL) }
        waitUntilExit()
        return false
    }
}

/// The pid file `dmb mirror` writes for each phone it mirrors.
public enum MirrorPIDFile {
    public static let bundleIdentifier = "tech.masivo.twin.mirror"

    /// The pid in `file` while Twin Mirror still runs as it; a pid that ended
    /// or now belongs to another app leaves the file stale, and it is removed.
    /// A bare development build has no bundle identifier and reads as stale.
    public static func read(_ file: URL, bundleIdentifier: (pid_t) -> String?) -> pid_t? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        guard let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              bundleIdentifier(pid) == Self.bundleIdentifier else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return pid
    }
}

/// Coordinates `--wait` with SIGTERM from before `launch()` through exit, so
/// a promotion arriving mid-launch never orphans a starting Twin Mirror and
/// never touches Swift globals from an async C signal handler.
public final class MirrorWaitSession: @unchecked Sendable {
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private let requestQuit: @Sendable (pid_t) -> Void
    private var terminated = false
    private var pid: pid_t?
    private var forwarded = false
    private var source: DispatchSourceSignal?

    public init(installSignalHandler: Bool = true, requestQuit: @escaping @Sendable (pid_t) -> Void) {
        self.requestQuit = requestQuit
        guard installSignalHandler else { return }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler { [weak self] in self?.requestTerminate() }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }

    public var isTerminated: Bool {
        lock.lock(); defer { lock.unlock() }
        return terminated
    }

    /// Marks the session as terminating and forwards the quit request once a
    /// target pid is attached.
    public func requestTerminate() {
        let target: pid_t?
        lock.lock()
        terminated = true
        if let pid, !forwarded {
            forwarded = true
            target = pid
        } else {
            target = nil
        }
        lock.unlock()
        if let target { requestQuit(target) }
        wake.signal()
    }

    /// Waits while `isAlive(pid)` holds. If termination was requested before
    /// or during wait, forwards the quit request and waits at most `grace`
    /// seconds for the mirror to exit.
    public func wait(
        for pid: pid_t,
        grace: TimeInterval = 1.5,
        isAlive: (pid_t) -> Bool = { kill($0, 0) == 0 }
    ) {
        let quitNow: Bool
        lock.lock()
        self.pid = pid
        if terminated && !forwarded {
            forwarded = true
            quitNow = true
        } else {
            quitNow = false
        }
        lock.unlock()
        if quitNow { requestQuit(pid) }

        var deadline: Date?
        while isAlive(pid) {
            if isTerminated && deadline == nil {
                deadline = Date().addingTimeInterval(grace)
            }
            if let deadline, Date() >= deadline { break }
            _ = wake.wait(timeout: .now() + .milliseconds(deadline == nil ? 250 : 25))
        }
    }
}
