import AppKit
import CoreMedia
import Testing
@testable import MirrorUI

private final class Recorder: InputSink {
    var onError: ((String) -> Void)?
    var touches: [String] = []
    var typed: [String] = []
    func touch(_ phase: TouchPhase, at point: CGPoint) { touches.append("\(phase.rawValue) \(point.x) \(point.y)") }
    func scroll(at point: CGPoint, by delta: CGVector) {}
    func type(_ text: String) { typed.append(text) }
    func key(_ usage: Int) { typed.append("key \(usage)") }
    func button(_ name: String) {}
}

/// A 300 × 600 mirror in a window that is never shown
@MainActor private func makeView() -> (MirrorView, Recorder, NSWindow) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    let view = MirrorView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
    window.contentView = view
    let recorder = Recorder()
    view.input = recorder
    return (view, recorder, window)
}

private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) -> NSEvent {
    // Window coordinates start at the bottom left
    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}

private func key(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                     keyCode: code)!
}

@MainActor @Test func aDragReachesThePhoneLiveFromTheTopLeft() {
    let (view, recorder, window) = makeView()
    view.mouseDown(with: mouse(.leftMouseDown, 150, 450, in: window))
    view.mouseDragged(with: mouse(.leftMouseDragged, 150, 300, in: window))
    view.mouseUp(with: mouse(.leftMouseUp, 150, 150, in: window))
    #expect(recorder.touches == ["down 0.5 0.25", "move 0.5 0.5", "up 0.5 0.75"])
}

@MainActor @Test func aPointerOutsideTheScreenStaysOnItsEdge() {
    let (view, recorder, window) = makeView()
    view.mouseDown(with: mouse(.leftMouseDown, 10, 590, in: window))
    view.mouseUp(with: mouse(.leftMouseUp, 400, -20, in: window))
    #expect(recorder.touches.last == "up 1.0 1.0")
}

@MainActor @Test func typingGoesToThePhoneButShortcutsDoNot() {
    let (view, recorder, _) = makeView()
    view.keyDown(with: key("a", code: 0))
    view.keyDown(with: key("\u{7F}", code: 51))
    view.keyDown(with: key("\r", code: 36))
    view.keyDown(with: key("\u{F700}", code: 126))  // up arrow
    view.keyDown(with: key("a", code: 0, flags: .command))
    #expect(recorder.typed == ["a", "\u{8}", "\n", "key 82"])
}

/// dmb-hid stand-in that records the JSON lines HIDInput writes
@MainActor @Test func aNudgeOfTheTrackpadNeverTapsThePhone() throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("dmb-hid-\(UUID()).sh")
    let log = script.appendingPathExtension("log")
    try "#!/bin/sh\necho ready\ncat > '\(log.path)'\n".write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)
    let hid = HIDInput(helper: script, udid: "TEST")
    try hid.start()
    hid.scroll(at: CGPoint(x: 0.5, y: 0.5), by: CGVector(dx: 0, dy: 0.005))
    hid.scroll(at: CGPoint(x: 0.5, y: 0.5), by: CGVector(dx: 0, dy: 0.005))
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))  // the scroll pauses
    hid.scroll(at: CGPoint(x: 0.5, y: 0.5), by: CGVector(dx: 0, dy: 0.02))
    hid.scroll(at: CGPoint(x: 0.5, y: 0.5), by: CGVector(dx: 0, dy: 0.02))
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    hid.stop()
    let phases = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .compactMap { $0["touch"] as? String }
    #expect(phases == ["down", "move", "move", "up"])
}

/// A frame of this size, as the capture path delivers them
private func frame(_ width: Int, _ height: Int) -> CMSampleBuffer {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
    return MJPEGSource.sampleBuffer(image: context.makeImage()!)!
}

@MainActor @Test func aPaddedFrameNeverSizesTheWindowBeforeTheScreenSize() async throws {
    let (view, _, _) = makeView()
    view.waitsForScreenSize = true
    // The Device Hub stream pads 30 × 60 to 32 × 64
    #expect(view.enqueue(frame(32, 64)) == nil)
    view.screenSize = CGSize(width: 30, height: 60)
    #expect(view.enqueue(frame(32, 64)) == CGSize(width: 30, height: 60))
    try await Task.sleep(for: .milliseconds(50))  // the main queue applies the crop
    #expect(view.display.videoGravity == .resize)
}

@MainActor @Test func fallingBackToCaptureShowsWholeFramesAgain() async throws {
    let (view, _, _) = makeView()
    view.waitsForScreenSize = true
    view.screenSize = CGSize(width: 30, height: 60)
    view.enqueue(frame(32, 64))
    try await Task.sleep(for: .milliseconds(50))
    #expect(view.display.videoGravity == .resize)
    view.resetForCapture()
    #expect(view.enqueue(frame(40, 80)) == CGSize(width: 40, height: 80))
    try await Task.sleep(for: .milliseconds(50))
    #expect(view.display.videoGravity == .resizeAspectFill)
    #expect(view.display.autoresizingMask == [.layerWidthSizable, .layerHeightSizable])
}

@MainActor @Test func keyFrameRequestsComeAtMostTwiceASecond() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("dmb-hid-\(UUID()).sh")
    let log = script.appendingPathExtension("log")
    try "#!/bin/sh\necho ready\ncat > '\(log.path)'\n".write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)
    let hid = HIDInput(helper: script, udid: "TEST")
    var ready = false
    hid.onReady = { ready = true }
    try hid.start()
    let deadline = Date().addingTimeInterval(3)
    while !ready && Date() < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(ready)
    hid.requestKeyframe()
    hid.requestKeyframe()
    hid.stop()
    let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
    #expect(lines == [#"{"keyframe":true}"#])
}

@MainActor @Test func aClickRightAfterAScrollKeepsItsFingerDown() throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("dmb-hid-\(UUID()).sh")
    let log = script.appendingPathExtension("log")
    try "#!/bin/sh\necho ready\ncat > '\(log.path)'\n".write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)
    let hid = HIDInput(helper: script, udid: "TEST")
    try hid.start()
    hid.scroll(at: CGPoint(x: 0.5, y: 0.5), by: CGVector(dx: 0, dy: 0.05))
    // Pressed within the scroll's 120 ms pause, held past it
    hid.touch(.down, at: CGPoint(x: 0.2, y: 0.2))
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    hid.touch(.up, at: CGPoint(x: 0.2, y: 0.2))
    hid.stop()
    let touches = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .compactMap { line in (line["touch"] as? String).map { "\($0) \(line["x"] as? Double ?? -1)" } }
    #expect(touches == ["down 0.5", "move 0.5", "up 0.5", "down 0.2", "up 0.2"])
}

@Test func decodeRecoveryDropsNonSyncFramesUntilKeyframe() {
    var recovery = DecodeRecovery(stallTimeout: 5)
    // Healthy frame passes straight through
    #expect(recovery.step(isSync: false, needsFlush: false, error: nil, now: 10)
        == .init(flush: false, enqueue: true, requestKeyframe: false, logError: nil, restartSession: false))

    // Failure on a P-frame flushes, logs once, drops the P-frame, and requests a keyframe
    #expect(recovery.step(isSync: false, needsFlush: true, error: "bad data", now: 11)
        == .init(flush: true, enqueue: false, requestKeyframe: true, logError: "bad data", restartSession: false))

    // Subsequent P-frames while waiting are dropped without re-logging
    #expect(recovery.step(isSync: false, needsFlush: false, error: nil, now: 12)
        == .init(flush: false, enqueue: false, requestKeyframe: true, logError: nil, restartSession: false))

    // Keyframe arrives: enqueued and clears waitingForKeyframe
    #expect(recovery.step(isSync: true, needsFlush: false, error: nil, now: 12.5)
        == .init(flush: false, enqueue: true, requestKeyframe: false, logError: nil, restartSession: false))

    // Next healthy P-frame clears stuckSince completely
    #expect(recovery.step(isSync: false, needsFlush: false, error: nil, now: 12.6)
        == .init(flush: false, enqueue: true, requestKeyframe: false, logError: nil, restartSession: false))
    #expect(recovery.stuckSince == nil)
}

@Test func decodeRecoveryRequestsRestartWhenStalledPastTimeout() {
    var recovery = DecodeRecovery(stallTimeout: 5)
    _ = recovery.step(isSync: false, needsFlush: true, error: "invalid session", now: 100)
    // Still stuck at +4.9s: no restart yet
    let before = recovery.step(isSync: false, needsFlush: false, error: nil, now: 104.9)
    #expect(!before.restartSession)
    #expect(!before.enqueue)
    // Past +5s: asks to restart session once, then resets timer
    let atTimeout = recovery.step(isSync: false, needsFlush: false, error: nil, now: 105.1)
    #expect(atTimeout.restartSession)
    let rightAfter = recovery.step(isSync: false, needsFlush: false, error: nil, now: 105.2)
    #expect(!rightAfter.restartSession)
    // Watchdog also fires if frames stop arriving for another stallTimeout
    let earlyWatchdog = recovery.checkWatchdog(now: 109.9)
    #expect(!earlyWatchdog)
    let lateWatchdog = recovery.checkWatchdog(now: 110.2)
    #expect(lateWatchdog)
}

@Test func isSyncFrameDistinguishesKeyframesFromNonSyncBuffers() {
    let sync = frame(16, 16)
    #expect(MirrorView.isSyncFrame(sync))

    let nonSync = frame(16, 16)
    let attachments = CMSampleBufferGetSampleAttachmentsArray(nonSync, createIfNecessary: true)!
    let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
    CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                         Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    #expect(!MirrorView.isSyncFrame(nonSync))
}

@MainActor @Test func hidInputRestartRespawnsHelperWithoutTriggeringDisconnect() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("dmb-hid-restart-\(UUID()).sh")
    let starts = script.appendingPathExtension("starts")
    try "#!/bin/sh\necho start >> '\(starts.path)'\necho ready\ncat > /dev/null\n"
        .write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)
    let hid = HIDInput(helper: script, udid: "TEST")
    var readyCount = 0
    var disconnects = 0
    hid.onReady = { readyCount += 1 }
    hid.onDisconnected = { disconnects += 1 }
    try hid.start()
    let waitReady: (Int) async throws -> Void = { target in
        let deadline = Date().addingTimeInterval(3)
        while readyCount < target && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    try await waitReady(1)
    #expect(readyCount == 1)
    hid.restart()
    try await waitReady(2)
    hid.stop()
    #expect(readyCount == 2)
    #expect(disconnects == 0)
    let lines = try String(contentsOf: starts, encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 2)
}

@MainActor @Test func cornerCurveUsesCircularForFullRoundAndContinuousForPhones() {
    let view = MirrorView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    view.cornerRadius = 56
    #expect(view.layer?.cornerCurve == .continuous)
    view.cornerRadius = 200
    #expect(view.layer?.cornerCurve == .circular)
}

@Test func hidInputRetriesTransientStartupErrorsAndFallsBackOnlyOnMissingDisplayService() {
    #expect(HIDInput.startupAction(forError: "error: CoreDevice: PasswordProtected", displayRetries: 0) == .locked)
    #expect(HIDInput.startupAction(forError: "error: no iPhone 00008150 on USB: NotFound", displayRetries: 0) == .waitingForUSB)
    #expect(
        HIDInput.startupAction(
            forError: "error: screenshot: Socket(Custom { kind: BrokenPipe, error: \"remote server connection closed\" })",
            displayRetries: 0
        ) == .retryTransient
    )
    #expect(HIDInput.startupAction(forError: "error: no display service: screen size timed out", displayRetries: 10) == .retryTransient)
    #expect(HIDInput.startupAction(forError: "error: no display service: ServiceNotFound", displayRetries: 0) == .retryDisplayService)
    #expect(HIDInput.startupAction(forError: "error: no display service: ServiceNotFound", displayRetries: 10) == .fallback)
}

@MainActor @Test func hidInputReportsLockedStatusWhenReconnectHitsPasswordProtectedAfterReady() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("dmb-hid-lock-\(UUID()).sh")
    let countFile = script.appendingPathExtension("count")
    let body = """
    #!/bin/sh
    if [ ! -f '\(countFile.path)' ]; then
        echo 1 > '\(countFile.path)'
        echo ready
        cat > /dev/null
    else
        echo "error: CoreDevice: PasswordProtected"
        exit 1
    fi
    """
    try body.write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)
    let hid = HIDInput(helper: script, udid: "TEST")
    var readyCount = 0
    var lockedCount = 0
    hid.onReady = { readyCount += 1 }
    hid.onLocked = { lockedCount += 1 }
    try hid.start()
    let waitFor: (@escaping () -> Bool) async throws -> Void = { condition in
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    try await waitFor { readyCount == 1 }
    hid.restart(reason: "no video after input")
    try await waitFor { lockedCount >= 1 }
    hid.stop()
    #expect(lockedCount >= 1)
}
