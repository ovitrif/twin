import Foundation
import Testing
@testable import DMBCore

@Test func aProcessThatIgnoresTerminateIsKilledAfterItsTimeout() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "trap '' TERM; exec sleep 30"]
    try process.run()
    let started = Date()
    #expect(process.waitUntilExit(timeout: 0.2, grace: 0.3) == false)
    #expect(!process.isRunning)
    #expect(Date().timeIntervalSince(started) < 5)
}

@Test func aQuickProcessEndsWithinItsTimeout() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    #expect(process.waitUntilExit(timeout: 5))
}

@Test func aMirrorPIDCountsOnlyWhileTwinMirrorHoldsIt() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-\(UUID()).pid")
    try "4242\n".write(to: file, atomically: true, encoding: .utf8)
    #expect(MirrorPIDFile.read(file) { $0 == 4242 ? MirrorPIDFile.bundleIdentifier : nil } == 4242)
    #expect(FileManager.default.fileExists(atPath: file.path))
    // The pid now belongs to another app: the file is stale
    #expect(MirrorPIDFile.read(file) { _ in "com.apple.Safari" } == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func mirrorWaitSessionForwardsTerminateBeforeAndDuringWait() {
    // Termination arriving before wait(for:) still forwards once and stops within grace
    let lock = NSLock()
    var forwarded: [pid_t] = []
    var alive = true
    let pre = MirrorWaitSession(installSignalHandler: false) { pid in
        lock.lock()
        forwarded.append(pid)
        alive = false
        lock.unlock()
    }
    pre.requestTerminate()
    #expect(pre.isTerminated)
    let started = Date()
    pre.wait(for: 9001, grace: 1.0) { _ in
        lock.lock(); defer { lock.unlock() }
        return alive
    }
    #expect(forwarded == [9001])
    #expect(Date().timeIntervalSince(started) < 0.5)

    // Termination arriving mid-wait wakes immediately and exits once the mirror ends
    forwarded = []
    alive = true
    let mid = MirrorWaitSession(installSignalHandler: false) { pid in
        lock.lock()
        forwarded.append(pid)
        alive = false
        lock.unlock()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) {
        mid.requestTerminate()
    }
    let midStart = Date()
    mid.wait(for: 9002, grace: 1.0) { _ in
        lock.lock(); defer { lock.unlock() }
        return alive
    }
    #expect(forwarded == [9002])
    #expect(Date().timeIntervalSince(midStart) < 0.5)

    // A hung mirror stops waiting after its grace timeout
    let hung = MirrorWaitSession(installSignalHandler: false) { _ in }
    hung.requestTerminate()
    let hungStart = Date()
    hung.wait(for: 9003, grace: 0.15) { _ in true }
    #expect(Date().timeIntervalSince(hungStart) >= 0.12)
    #expect(Date().timeIntervalSince(hungStart) < 0.6)
}
