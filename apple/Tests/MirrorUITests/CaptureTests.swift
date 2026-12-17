import AVFoundation
import CoreImage
import XCTest
@testable import MirrorUI

final class CaptureTests: XCTestCase {
    func testTargetsTakeTheirPhones() {
        XCTAssertEqual(CaptureTarget.both.sides(from: [.android, .iphone]), [.android, .iphone])
        XCTAssertEqual(CaptureTarget.android.sides(from: [.android, .iphone]), [.android])
        XCTAssertEqual(CaptureTarget.iphone.sides(from: [.android]), [])
        XCTAssertEqual(CaptureTarget(argument: "Pixel"), .android)
        XCTAssertEqual(CaptureTarget(argument: "IPHONE"), .iphone)
        XCTAssertNil(CaptureTarget(argument: "ipad"))
    }

    func testLayoutGivesEveryPhoneTheLongestSide() {
        let layout = CaptureLayout.make(screens: [CGSize(width: 1080, height: 2400), CGSize(width: 1260, height: 2736)],
                                        gapRatio: 12.0 / 900)
        XCTAssertEqual(layout.rects[0].height, 2736)
        XCTAssertEqual(layout.rects[0].width, 1231)
        XCTAssertEqual(layout.rects[1], CGRect(x: 1231 + 36, y: 0, width: 1260, height: 2736))
        XCTAssertEqual(layout.size, CGSize(width: 1231 + 36 + 1260, height: 2736))
    }

    func testATurnedPhoneLiesAcrossCentered() {
        let layout = CaptureLayout.make(screens: [CGSize(width: 2400, height: 1080), CGSize(width: 1260, height: 2736)],
                                        gapRatio: 0)
        XCTAssertEqual(layout.rects[0].width, 2736)
        XCTAssertEqual(layout.rects[0].height, 1231)
        XCTAssertEqual(layout.rects[0].minY, ((2736 - 1231) / 2.0).rounded())
        XCTAssertEqual(layout.size.height, 2736)
    }

    func testOnePhoneHasNoGap() {
        let layout = CaptureLayout.make(screens: [CGSize(width: 1260, height: 2736)], gapRatio: 0.5)
        XCTAssertEqual(layout.size, CGSize(width: 1260, height: 2736))
    }

    func testVideoSizeKeepsPhoneResolutionWhenTheEncoderTakesIt() {
        XCTAssertEqual(videoSize(for: CGSize(width: 2527, height: 2736)), CGSize(width: 2526, height: 2736))
        let big = videoSize(for: CGSize(width: 4032, height: 2736))
        XCTAssertLessThanOrEqual(big.width * big.height, 9_437_184)
        XCTAssertEqual(big.width.truncatingRemainder(dividingBy: 2), 0)
        XCTAssertEqual((big.width / big.height), 4032.0 / 2736, accuracy: 0.01)
        XCTAssertLessThanOrEqual(videoSize(for: CGSize(width: 9000, height: 1000)).width, 4096)
    }

    func testFileNamesTakeTheNextFreeNumber() {
        let folder = URL(fileURLWithPath: "/tmp/qa")
        let date = Date(timeIntervalSince1970: 0)
        let taken: Set<String> = ["/tmp/qa/\(CaptureNames.time.string(from: date)) both.png"]
        let url = CaptureNames.file(in: folder, target: .both, ext: "png", date: date) { taken.contains($0.path) }
        XCTAssertEqual(url.lastPathComponent, "\(CaptureNames.time.string(from: date)) both 2.png")
    }

    func testCapturesListNewestFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("captures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("2026-11-30"), new = root.appendingPathComponent("2026-12-01")
        for folder in [old, new] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let files = [old.appendingPathComponent("a.png"), new.appendingPathComponent("b.mp4"),
                     new.appendingPathComponent("c.png"), new.appendingPathComponent("notes.txt")]
        for (i, file) in files.enumerated() {
            try Data([1]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1000 + i))],
                                                  ofItemAtPath: file.path)
        }
        XCTAssertEqual(Capturer.captures(in: root, limit: 8).map(\.lastPathComponent), ["c.png", "b.mp4", "a.png"])
        XCTAssertEqual(Capturer.captures(in: root, limit: 1).map(\.lastPathComponent), ["c.png"])
    }

    func testSettingsRoundTrip() {
        let defaults = UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!
        XCTAssertTrue(CaptureSettings.load(defaults).showTouches)
        var settings = CaptureSettings()
        settings.showTouches = false
        settings.framed = true
        settings.fps = 30
        settings.folder = URL(fileURLWithPath: "/tmp/elsewhere")
        settings.save(defaults)
        let loaded = CaptureSettings.load(defaults)
        XCTAssertFalse(loaded.showTouches)
        XCTAssertTrue(loaded.framed)
        XCTAssertEqual(loaded.fps, 30)
        XCTAssertEqual(loaded.folder.path, "/tmp/elsewhere")
    }

    /// A pane of one color, like a phone's screen
    private func screen(_ color: CIColor, _ size: CGSize) -> CIImage {
        CIImage(color: color).cropped(to: CGRect(origin: .zero, size: size))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let data = CFDataGetBytePtr(image.dataProvider!.data)!
        let offset = y * image.bytesPerRow + x * 4
        return [data[offset], data[offset + 1], data[offset + 2], data[offset + 3]]
    }

    func testComposePlacesPhonesAndRoundsTheirCorners() throws {
        let renderer = CaptureRenderer()
        var style = CaptureRenderer.Style()
        style.cornerRatio = 0.1
        style.background = nil
        style.gapRatio = 0.1
        let panes = [CapturePane(side: .android, image: screen(.red, CGSize(width: 100, height: 200))),
                     CapturePane(side: .iphone, image: screen(.blue, CGSize(width: 100, height: 200)))]
        let image = try XCTUnwrap(renderer.compose(panes, style: style))
        XCTAssertEqual(image.extent, CGRect(x: 0, y: 0, width: 220, height: 200))
        let cg = try XCTUnwrap(renderer.cgImage(image))
        // Rows run from the top in a CGImage
        XCTAssertEqual(pixel(cg, 50, 100), [255, 0, 0, 255])
        XCTAssertEqual(pixel(cg, 170, 100), [0, 0, 255, 255])
        XCTAssertEqual(pixel(cg, 110, 100)[3], 0, "the gap stays clear")
        XCTAssertEqual(pixel(cg, 0, 0)[3], 0, "the corner is rounded off")
    }

    func testFramedCaptureHasAMarginAndBackdrop() throws {
        let renderer = CaptureRenderer()
        var style = CaptureRenderer.Style()
        style.framed = true
        style.cornerRatio = 0.1
        let image = try XCTUnwrap(renderer.compose([CapturePane(side: .iphone, image: screen(.green, CGSize(width: 100, height: 200)))],
                                                   style: style))
        XCTAssertEqual(image.extent.width, 100 + 2 * 12)
        let cg = try XCTUnwrap(renderer.cgImage(image))
        XCTAssertEqual(pixel(cg, 2, 2)[3], 255, "the backdrop fills the margin")
    }

    func testTouchShowsOnlyWhileShown() throws {
        let renderer = CaptureRenderer()
        var style = CaptureRenderer.Style()
        style.background = nil
        var pane = CapturePane(side: .android, image: screen(.black, CGSize(width: 400, height: 800)))
        pane.touch = CGPoint(x: 0.5, y: 0.25)
        pane.touchStrength = 1
        let cg = try XCTUnwrap(renderer.cgImage(try XCTUnwrap(renderer.compose([pane], style: style))))
        XCTAssertGreaterThan(pixel(cg, 200, 200)[0], 40, "a touch lightens the screen under it")
        style.showTouches = false
        let plain = try XCTUnwrap(renderer.cgImage(try XCTUnwrap(renderer.compose([pane], style: style))))
        XCTAssertEqual(pixel(plain, 200, 200)[0], 0)
    }

    func testRecorderWritesAPlayableVideo() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try CaptureRecorder(url: url, size: CGSize(width: 320, height: 640), fps: 30)
        let renderer = CaptureRenderer()
        let frame = screen(.red, CGSize(width: 320, height: 640))
        // The encoder takes frames at its own pace; wait for each like the timer would
        func add(_ now: TimeInterval) {
            let before = recorder.frames
            for _ in 0..<200 where recorder.frames == before && !recorder.isPaused {
                recorder.append(now: now) { renderer.render(frame, into: $0) }
                if recorder.frames == before { usleep(5_000) }
            }
        }
        for i in 0..<30 { add(100 + Double(i) / 30) }
        recorder.pause(now: 101)
        recorder.append(now: 101.5) { renderer.render(frame, into: $0) }
        recorder.resume(now: 103)
        add(103.1)
        XCTAssertEqual(recorder.frames, 31, "nothing is added while paused")
        XCTAssertEqual(recorder.elapsed(now: 103.1), 1.1, accuracy: 0.01, "the pause is left out")
        let done = expectation(description: "finished")
        var result: Result<URL, Error>?
        recorder.finish { result = $0; done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(try result?.get(), url)
        let asset = AVURLAsset(url: url)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize, CGSize(width: 320, height: 640))
        XCTAssertEqual(asset.duration.seconds, 1.1 + 1.0 / 30, accuracy: 0.05)
    }

    func testRecorderWithoutFramesSavesNothing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).mp4")
        let recorder = try CaptureRecorder(url: url, size: CGSize(width: 64, height: 64), fps: 30)
        let done = expectation(description: "finished")
        var failure: Error?
        recorder.finish {
            if case .failure(let error) = $0 { failure = error }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(failure as? CaptureError, .noFrames)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testClock() {
        XCTAssertEqual(clock(42.9), "0:42")
        XCTAssertEqual(clock(3723), "1:02:03")
    }

    @MainActor func testSinglePhoneBarAlignsShotAndRecordLeftWithFlexSpaceBeforeCaptures() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 900))
        let capturer = Capturer()
        let bar = CaptureBar(window: window, capturer: capturer)
        bar.panes = { [(.android, NSRect(x: 0, y: 0, width: 420, height: 900), "Pixel 10 Pro", false)] }
        bar.layoutForTesting()

        let single = bar.buttonFrames
        let rightInset = bar.barFrame.width - single.more.maxX
        XCTAssertEqual(single.shot.minX, rightInset, "Shot should align flush to the left inset when no target picker is shown")
        XCTAssertEqual(single.record.minX, single.shot.maxX + 4, "Record should sit right beside Shot")
        XCTAssertGreaterThan(single.captures.minX - single.record.maxX, 16, "Flexible space should separate Record and Captures")
        XCTAssertEqual(single.more.minX, single.captures.maxX, "More button should sit beside Captures on the right")

        // With two phones side by side, Shot & Record remain centered between the target picker and Captures
        window.setFrame(NSRect(x: 100, y: 100, width: 840, height: 900), display: false)
        bar.panes = {
            [(.android, NSRect(x: 0, y: 0, width: 414, height: 900), "Pixel 10 Pro", false),
             (.iphone, NSRect(x: 426, y: 0, width: 414, height: 900), "iPhone", false)]
        }
        bar.layoutForTesting()
        let pair = bar.buttonFrames
        let midCenter = (pair.shot.minX + pair.record.maxX) / 2
        XCTAssertEqual(midCenter, bar.barFrame.width / 2, accuracy: 2, "Two-phone bar should keep Shot and Record centered")
    }

    func testCaptureBarStaysOpenAcrossTransparentWatchCutoutAndOnCommandHold() {
        let windowFrame = NSRect(x: 100, y: 200, width: 850, height: 980)
        let barFrame = NSRect(x: 100, y: 142, width: 850, height: 48)
        // Transparent region below the circular watch inside windowFrame (Path 1)
        let belowWatch = NSPoint(x: 750, y: 300)

        // When hidden and without Command, passing through empty cutout does not pop up the bar
        XCTAssertFalse(CaptureBar.shouldShow(
            mouse: belowWatch, windowFrame: windowFrame, barFrame: barFrame,
            shown: false, commandHeld: false, overOwnWindow: false, overBarOrToast: false,
            isWindowAboveMirror: { false }
        ))

        // Once shown, crossing the transparent cutout toward Captures keeps the bar open
        XCTAssertTrue(CaptureBar.shouldShow(
            mouse: belowWatch, windowFrame: windowFrame, barFrame: barFrame,
            shown: true, commandHeld: false, overOwnWindow: false, overBarOrToast: false,
            isWindowAboveMirror: { false }
        ))

        // Holding Command inside the window/bar rectangle reveals the bar even from the cutout
        XCTAssertTrue(CaptureBar.shouldShow(
            mouse: belowWatch, windowFrame: windowFrame, barFrame: barFrame,
            shown: false, commandHeld: true, overOwnWindow: false, overBarOrToast: false,
            isWindowAboveMirror: { false }
        ))

        // If another app's window sits above Twin at that spot, the bar hides
        XCTAssertFalse(CaptureBar.shouldShow(
            mouse: belowWatch, windowFrame: windowFrame, barFrame: barFrame,
            shown: true, commandHeld: true, overOwnWindow: false, overBarOrToast: false,
            isWindowAboveMirror: { true }
        ))

        // Outside the window + bar rectangle, the bar hides
        XCTAssertFalse(CaptureBar.shouldShow(
            mouse: NSPoint(x: 1100, y: 300), windowFrame: windowFrame, barFrame: barFrame,
            shown: true, commandHeld: true, overOwnWindow: false, overBarOrToast: false,
            isWindowAboveMirror: { false }
        ))

        XCTAssertEqual(CaptureBar.shortTitle(title: "Pixel Watch 3", isWatch: true), "Watch")
        XCTAssertEqual(CaptureBar.shortTitle(title: "Pixel 10 Pro", isWatch: false), "Pixel")
    }

    func testPausedRecordingUsesDistinctAmberVisualState() {
        XCTAssertNil(CaptureBar.barTintColor(recording: false, paused: false))
        let liveTint = CaptureBar.barTintColor(recording: true, paused: false)
        let pausedTint = CaptureBar.barTintColor(recording: true, paused: true)
        XCTAssertNotNil(liveTint)
        XCTAssertNotNil(pausedTint)
        XCTAssertNotEqual(liveTint, pausedTint, "Paused capture bar must not keep the live red tint")

        let liveRing = CaptureRing.recordingStyle(paused: false)
        let pausedRing = CaptureRing.recordingStyle(paused: true)
        XCTAssertEqual(liveRing.color, .systemRed)
        XCTAssertEqual(pausedRing.color, .systemOrange)
        XCTAssertNotEqual(liveRing.color, pausedRing.color, "Paused border ring must clearly differ from live red recording")
    }

    func testScreenChangeDetectorEmitsAfterChangeSettles() {
        var detector = ScreenChangeDetector(changeThreshold: 0.02, settleInterval: 0.4, maxAnimationInterval: 2.0)
        let dark = [UInt8](repeating: 20, count: 256)
        let bright = [UInt8](repeating: 200, count: 256)
        XCTAssertNil(detector.observe(dark, at: 10.0))
        XCTAssertNil(detector.observe(dark, at: 10.25))
        // Screen changes at 10.5 — does not emit immediately while animating
        XCTAssertNil(detector.observe(bright, at: 10.5))
        XCTAssertNil(detector.observe(bright, at: 10.75))
        // Once settled past settleInterval (10.5 + 0.4), emits the diff
        let diff = detector.observe(bright, at: 11.0)
        XCTAssertNotNil(diff)
        XCTAssertGreaterThan(diff ?? 0, 0.5)
        // Stable afterwards: no duplicate emission
        XCTAssertNil(detector.observe(bright, at: 11.5))
    }

    func testAgentSessionStoreSeparatesLiveAndNamedSessionsAndActors() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("twin-sess-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentSessionStore(root: root)
        XCTAssertEqual(store.activeDirectory().id, "live")
        XCTAssertFalse(store.activeDirectory().isNamed)

        store.recordAction(actor: .human, device: "watch", title: "Watch", kind: "tap", extra: ["x": 0.5, "y": 0.5])
        store.recordAction(actor: .agent, device: "iphone", title: "iPhone", kind: "button", extra: ["button": "home"])
        store.flushForTesting()

        let liveEvents = try String(contentsOf: store.liveDirectory.appendingPathComponent("events.jsonl"), encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(liveEvents.count, 2)
        XCTAssertTrue(liveEvents[0].contains("\"actor\":\"human\""))
        XCTAssertTrue(liveEvents[1].contains("\"actor\":\"agent\""))

        // Pointing `current` at a named session routes subsequent events there
        let named = root.appendingPathComponent("2026-12-09_qa-run", isDirectory: true)
        try FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: store.currentLink, withDestinationURL: named)
        XCTAssertEqual(store.activeDirectory().id, "2026-12-09_qa-run")
        XCTAssertTrue(store.activeDirectory().isNamed)

        store.recordAction(actor: .agent, device: "android", title: "Pixel", kind: "tap", extra: ["x": 0.2, "y": 0.8])
        store.flushForTesting()
        let namedEvents = try String(contentsOf: named.appendingPathComponent("events.jsonl"), encoding: .utf8)
        XCTAssertTrue(namedEvents.contains("\"device\":\"android\""))
        XCTAssertTrue(namedEvents.contains("\"actor\":\"agent\""))
    }

    func testAgentInputNormalizeSupportsNormalizedAndPixelCoordinates() {
        let screen = CGSize(width: 1080, height: 2400)
        let norm = AgentInputController.normalize(x: 0.5, y: 0.25, screenSize: screen)
        XCTAssertEqual(norm.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(norm.y, 0.25, accuracy: 0.001)

        let px = AgentInputController.normalize(x: 540, y: 1200, screenSize: screen)
        XCTAssertEqual(px.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(px.y, 0.5, accuracy: 0.001)
    }

    func testScreenChangeDetectorIgnoresClockTicksButTriggersOnNotifications() {
        // 1. Phone status-bar clock tick (2 cells in row 0) is ignored
        var phoneDetector = ScreenChangeDetector(changeThreshold: 0.012, settleInterval: 0.4, isWatch: false)
        let base = [UInt8](repeating: 10, count: 256)
        var clockTick = base
        clockTick[1] = 240
        clockTick[2] = 240
        XCTAssertNil(phoneDetector.observe(base, at: 0.0))
        XCTAssertNil(phoneDetector.observe(clockTick, at: 0.25))
        XCTAssertNil(phoneDetector.observe(clockTick, at: 0.8))

        // 2. Heads-up OS notification banner across top rows still triggers
        var banner = base
        for idx in 0..<48 { banner[idx] = 220 }
        XCTAssertNil(phoneDetector.observe(banner, at: 1.0))
        let bannerDiff = phoneDetector.observe(banner, at: 1.5)
        XCTAssertNotNil(bannerDiff)

        // 3. Watch top-center clock pill tick (rows 0..1, cols 4..11) is ignored
        var watchDetector = ScreenChangeDetector(changeThreshold: 0.012, settleInterval: 0.4, isWatch: true)
        var watchClock = base
        for row in 0...1 {
            for col in 4...11 {
                watchClock[row * 16 + col] = 240
            }
        }
        XCTAssertNil(watchDetector.observe(base, at: 0.0))
        XCTAssertNil(watchDetector.observe(watchClock, at: 0.25))
        XCTAssertNil(watchDetector.observe(watchClock, at: 0.8))

        // 4. Downsample places top of CIImage in row 0
        let topWhite = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
            .cropped(to: CGRect(x: 0, y: 80, width: 100, height: 20))
        let bottomBlack = CIImage(color: CIColor(red: 0, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 100, height: 80))
        let composed = topWhite.composited(over: bottomBlack).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let gray = CGColorSpaceCreateDeviceGray()
        let ctx = CIContext(options: [.workingColorSpace: gray])
        let grid = ScreenWatcher.downsampleTopDownLuma16(composed, context: ctx, colorSpace: gray)!
        XCTAssertGreaterThan(grid[0], 200)
        XCTAssertLessThan(grid[255], 30)
    }

    func testGlassScrimAdaptsToAppearanceAndReduceTransparency() {
        let dark = glassScrimColor(isDark: true, reduceTransparency: false)
        let darkReduced = glassScrimColor(isDark: true, reduceTransparency: true)
        let light = glassScrimColor(isDark: false, reduceTransparency: false)

        XCTAssertLessThan(dark.redComponent, 0.2)
        XCTAssertGreaterThan(light.redComponent, 0.9)
        XCTAssertGreaterThan(dark.alphaComponent, 0.65)
        XCTAssertGreaterThan(darkReduced.alphaComponent, dark.alphaComponent)
    }

    func testMakeGlassLayersScrimBetweenBackdropAndContent() {
        let made = makeGlass(cornerRadius: 14)
        made.container.frame = NSRect(x: 0, y: 0, width: 296, height: 228)
        made.container.layoutSubtreeIfNeeded()
        XCTAssertEqual(made.content.frame, made.container.bounds)
        if #available(macOS 26.0, *) {
            XCTAssertEqual(made.container.subviews.count, 3)
            XCTAssertTrue(made.container.subviews[1] is GlassScrimView)
            XCTAssertTrue(made.container.subviews[2] === made.content)
            XCTAssertNil(made.container.subviews[1].hitTest(NSPoint(x: 10, y: 10)))
        }
    }

    func testPermissionGuideLayoutDocksBelowSettingsAndFlipsWhenNearBottom() {
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 944)
        // Standard placement: System Settings near middle-top of screen
        let settings = NSRect(x: 300, y: 260, width: 715, height: 560)
        let below = PermissionGuideLayout.panelFrame(settingsFrame: settings, visibleFrame: visible)
        XCTAssertEqual(below.maxY, settings.minY - PermissionGuideLayout.gap, accuracy: 0.5)
        XCTAssertEqual(below.maxX, settings.maxX - 14, accuracy: 0.5)
        XCTAssertTrue(visible.contains(below))

        // Near bottom: flips cleanly above System Settings
        let lowSettings = NSRect(x: 300, y: 40, width: 715, height: 560)
        let above = PermissionGuideLayout.panelFrame(settingsFrame: lowSettings, visibleFrame: visible)
        XCTAssertEqual(above.minY, lowSettings.maxY + PermissionGuideLayout.gap, accuracy: 0.5)
        XCTAssertTrue(visible.contains(above))

        // CoreGraphics (top-left) -> AppKit (bottom-left) conversion
        let converted = PermissionGuideLayout.appKitRect(
            fromCGRect: CGRect(x: 200, y: 100, width: 715, height: 560),
            primaryScreenHeight: 982
        )
        XCTAssertEqual(converted.origin.x, 200)
        XCTAssertEqual(converted.origin.y, 982 - 660)
        XCTAssertEqual(converted.size, NSSize(width: 715, height: 560))
    }

    func testPermissionDeniedDetectionRecognizesPosixAndCocoaErrors() {
        let eperm = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        let notFound = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)
        XCTAssertTrue(PermissionStateStore.isPermissionDenied(eperm))
        XCTAssertTrue(PermissionStateStore.isPermissionDenied(cocoa))
        XCTAssertFalse(PermissionStateStore.isPermissionDenied(notFound))
    }

    func testGroupedCapturesBucketsByRelativeDayAndExcludesArchived() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("grouped-captures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15))!

        let days: [(String, [String])] = [
            ("2026-12-17", ["15.05.00 both.png", "14.10.00 android.mp4"]),
            ("2026-12-16", ["18.00.00 iphone.mp4"]),
            ("2026-12-14", ["11.20.00 both.png"]),
            ("2026-12-09", ["09.00.00 android.png"]),
        ]
        var archivedFile: URL!
        for (day, files) in days {
            let dir = root.appendingPathComponent(day, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (idx, name) in files.enumerated() {
                let url = dir.appendingPathComponent(name)
                try Data([1]).write(to: url)
                try FileManager.default.setAttributes(
                    [.modificationDate: now.addingTimeInterval(Double(-idx * 60))],
                    ofItemAtPath: url.path
                )
                if name == "14.10.00 android.mp4" { archivedFile = url }
            }
        }

        let suite = "capture-archive-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CaptureArchiveStore(defaults: defaults)
        store.archive(archivedFile)
        XCTAssertTrue(store.contains(archivedFile))

        // Persists across reload
        let reloaded = CaptureArchiveStore(defaults: defaults)
        XCTAssertTrue(reloaded.contains(archivedFile))

        let result = Capturer.groupedCaptures(
            in: root,
            ignored: reloaded.archivedPaths,
            limit: 20,
            now: now,
            calendar: cal
        )
        XCTAssertFalse(result.permissionDenied)
        XCTAssertEqual(result.sections.map(\.title), ["Today", "Yesterday", "3 days ago", "Last week"])
        XCTAssertEqual(result.sections[0].urls.map(\.lastPathComponent), ["15.05.00 both.png"])
        XCTAssertTrue(result.sections[0].isToday)
        XCTAssertFalse(result.sections[1].isToday)
        XCTAssertEqual(result.sections[1].urls.map(\.lastPathComponent), ["18.00.00 iphone.mp4"])
    }
}
