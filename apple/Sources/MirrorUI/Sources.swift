import AVFoundation
import CoreMediaIO
import AppKit
import DMBCore

/// Delivers the phone's screen as sample buffers, on any queue.
protocol FrameSource: AnyObject {
    var onFrame: ((CMSampleBuffer) -> Void)? { get set }
    var onStatus: ((String) -> Void)? { get set }
    var onDisconnected: (() -> Void)? { get set }
    func start()
    func stop()
}

/// The iPhone's screen over USB: the muxed capture device QuickTime uses.
final class CaptureSource: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onStatus: ((String) -> Void)?
    var onDisconnected: (() -> Void)?
    private let name: String?
    private let session = AVCaptureSession()
    /// The session changes, starts and stops only on this queue
    private let queue = DispatchQueue(label: "dmb.capture", qos: .userInteractive)
    private var observers: [NSObjectProtocol] = []
    private var cameraGuide: PermissionGuidePanel?
    private var showedCameraGuide = false

    /// `name` is the phone's name as `devicectl` reports it; nil takes the first iPhone.
    init(name: String?) { self.name = name }

    static func allowScreenCaptureDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
                                  UInt32(MemoryLayout<UInt32>.size), &allow)
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            onStatus?("Allow camera access to see the iPhone")
            AVCaptureDevice.requestAccess(for: .video) { _ in DispatchQueue.main.async { self.start() } }
            return
        default:
            onStatus?("Camera access is off for Twin.\nTurn it on in System Settings › Privacy & Security › Camera.")
            if !showedCameraGuide {
                showedCameraGuide = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let guide = PermissionGuidePanel(permission: .camera)
                    guide.onDismiss = { [weak self] in
                        self?.cameraGuide = nil
                        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                            self?.start()
                        }
                    }
                    self.cameraGuide = guide
                    guide.show(openSystemSettings: true)
                }
            }
            return
        }
        Self.allowScreenCaptureDevices()
        onStatus?("Waiting for \(name ?? "the iPhone")…")
        // The phone shows up a moment after the property is set, and again
        // after each replug; an unplug leaves its input stale until removed
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) {
                [weak self] _ in self?.attach()
            },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) {
                [weak self] note in
                if let device = note.object as? AVCaptureDevice { self?.detach(device) }
            },
        ]
        attach()
    }

    private func findDevice() -> AVCaptureDevice? {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
            .filter { $0.modelID == "iOS Device" }
        guard let name else { return devices.first }
        // devicectl and the capture device may spell the name apart; with one
        // iPhone plugged in it is that one
        return devices.first { $0.localizedName == name } ?? (devices.count == 1 ? devices.first : nil)
    }

    private func attach() {
        queue.async { [weak self] in self?.attachOnQueue() }
    }

    private func attachOnQueue() {
        guard session.inputs.isEmpty, let device = findDevice() else { return }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                onStatus?("\(device.localizedName) is busy in another app")
                return
            }
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            onStatus?("Starting \(device.localizedName)…")
            session.startRunning()
        } catch {
            onStatus?("Cannot open \(device.localizedName): \(error.localizedDescription)")
        }
    }

    /// Drops the unplugged phone's input and output, so its replug attaches afresh
    private func detach(_ device: AVCaptureDevice) {
        queue.async { [weak self] in
            guard let self else { return }
            let stale = self.session.inputs.filter { ($0 as? AVCaptureDeviceInput)?.device == device }
            guard !stale.isEmpty else { return }
            self.session.beginConfiguration()
            stale.forEach(self.session.removeInput)
            self.session.outputs.forEach(self.session.removeOutput)
            self.session.commitConfiguration()
            self.onStatus?("Waiting for \(self.name ?? "the iPhone")…")
            DispatchQueue.main.async { self.onDisconnected?() }
        }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        queue.async { self.session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        onFrame?(sampleBuffer)
    }
}

/// Plays video files in turn, in a loop, as if they came from a phone, for
/// testing without one. A portrait file then a landscape one plays a rotation.
final class ReplaySource: FrameSource {
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onStatus: ((String) -> Void)?
    var onDisconnected: (() -> Void)?
    private let urls: [URL]
    private let queue = DispatchQueue(label: "dmb.replay", qos: .userInteractive)
    private var running = false

    init(urls: [URL]) { self.urls = urls }

    func start() {
        running = true
        queue.async { self.loop() }
    }

    func stop() { running = false }

    private func loop() {
        var index = 0
        while running {
            let url = urls[index % urls.count]
            index += 1
            let asset = AVURLAsset(url: url)
            guard let track = Self.videoTrack(of: asset),
                  let reader = try? AVAssetReader(asset: asset) else {
                DispatchQueue.main.async { self.onStatus?("Cannot read \(url.lastPathComponent)") }
                return
            }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            reader.startReading()
            let started = CACurrentMediaTime()
            var first: CMTime?
            while running, let buffer = output.copyNextSampleBuffer() {
                let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
                if first == nil { first = pts }
                let due = started + (pts - first!).seconds
                let wait = due - CACurrentMediaTime()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                onFrame?(buffer)
            }
        }
    }

    /// The file's first video track; this queue waits for the load
    private static func videoTrack(of asset: AVURLAsset) -> AVAssetTrack? {
        let loaded = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        asset.loadTracks(withMediaType: .video) { tracks, _ in
            track = tracks?.first
            loaded.signal()
        }
        loaded.wait()
        return track
    }
}

/// A Motion JPEG stream such as WebDriverAgent's on port 9100, for a
/// simulator or a phone off the cable.
final class MJPEGSource: NSObject, FrameSource, URLSessionDataDelegate {
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onStatus: ((String) -> Void)?
    var onDisconnected: (() -> Void)?
    private let url: URL
    private let lock = NSLock()
    private var session: URLSession?
    private var stopped = false
    private var buffer = Data()
    /// More than this without a whole JPEG is not a Motion JPEG stream
    static let maxBuffer = 16 << 20

    init(url: URL) { self.url = url }

    func start() {
        // A session keeps its delegate until invalidated, so a retry ends the last one
        let session = lock.withLock { () -> URLSession? in
            guard !stopped else { return nil }
            self.session?.invalidateAndCancel()
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            self.session = session
            return session
        }
        guard let session else { return }
        onStatus?("Connecting to \(url.host ?? "stream")…")
        session.dataTask(with: url).resume()
    }

    func stop() {
        let session = lock.withLock { () -> URLSession? in
            stopped = true
            defer { self.session = nil }
            return self.session
        }
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        if let latest = Self.takeLatestJPEG(&buffer), let frame = Self.sampleBuffer(jpeg: latest) { onFrame?(frame) }
    }

    /// The newest whole JPEG in `buffer`, which keeps only what follows it;
    /// a buffer past `limit` with none is dropped
    static func takeLatestJPEG(_ buffer: inout Data, limit: Int = maxBuffer) -> Data? {
        var latest: Data?
        while let soi = buffer.range(of: Data([0xFF, 0xD8])),
              let eoi = buffer.range(of: Data([0xFF, 0xD9]), in: soi.upperBound..<buffer.endIndex) {
            latest = buffer.subdata(in: soi.lowerBound..<eoi.upperBound)
            buffer.removeSubrange(buffer.startIndex..<eoi.upperBound)
        }
        if buffer.count > limit { buffer = Data() }
        return latest
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A stopped source, or a retry already under way, has moved on
        guard lock.withLock({ session === self.session }) else { return }
        session.finishTasksAndInvalidate()
        DispatchQueue.main.async { self.onStatus?("Stream ended, retrying…") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }

    static func sampleBuffer(jpeg: Data) -> CMSampleBuffer? {
        guard let image = NSBitmapImageRep(data: jpeg)?.cgImage else { return nil }
        return sampleBuffer(image: image)
    }

    static func sampleBuffer(image: CGImage) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, attrs, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: image.width,
                                height: image.height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }
}

/// Watches a Device Hub video stream for silent stalls where iOS stops sending
/// video frames (for example after an auto-lock/unlock) while CoreDevice HID
/// stays open and accepts input.
///
/// Recovery probes with a keyframe request (RTCP PLI+FIR) before restarting so
/// an idle or static healthy screen is never interrupted unnecessarily.
struct VideoLiveness {
    struct Action: Equatable {
        var requestKeyframe = false
        var restartReason: String?
    }

    let inputProbeDelay: TimeInterval
    let staleSilenceThreshold: TimeInterval
    let idleProbeDelay: TimeInterval
    let probeGrace: TimeInterval
    let undecodableTimeout: TimeInterval

    private(set) var sessionReadyAt: TimeInterval?
    private(set) var lastFrameAt: TimeInterval?
    private(set) var firstInputAt: TimeInterval?
    private(set) var inputCount = 0
    private(set) var strongInput = false
    private(set) var probedAt: TimeInterval?
    private(set) var undecodableSince: TimeInterval?

    init(inputProbeDelay: TimeInterval = 1.5,
         staleSilenceThreshold: TimeInterval = 65,
         idleProbeDelay: TimeInterval = 90,
         probeGrace: TimeInterval = 2.5,
         undecodableTimeout: TimeInterval = 3.0) {
        self.inputProbeDelay = inputProbeDelay
        self.staleSilenceThreshold = staleSilenceThreshold
        self.idleProbeDelay = idleProbeDelay
        self.probeGrace = probeGrace
        self.undecodableTimeout = undecodableTimeout
    }

    mutating func resetForSession() {
        sessionReadyAt = nil
        lastFrameAt = nil
        firstInputAt = nil
        inputCount = 0
        strongInput = false
        probedAt = nil
        undecodableSince = nil
    }

    mutating func noteReady(at now: TimeInterval) {
        sessionReadyAt = now
    }

    mutating func noteFrame(at now: TimeInterval) {
        lastFrameAt = now
        firstInputAt = nil
        inputCount = 0
        strongInput = false
        probedAt = nil
        undecodableSince = nil
    }

    mutating func noteUndecodableUnit(at now: TimeInterval) -> Action {
        if undecodableSince == nil { undecodableSince = now }
        if let since = undecodableSince, now - since >= undecodableTimeout {
            undecodableSince = now
            return Action(requestKeyframe: true, restartReason: "undecodable video units")
        }
        return Action(requestKeyframe: true)
    }

    mutating func noteInput(strong: Bool, at now: TimeInterval) {
        guard sessionReadyAt != nil else { return }
        if firstInputAt == nil { firstInputAt = now }
        inputCount += 1
        let stale = lastFrameAt.map { now - $0 >= staleSilenceThreshold } ?? true
        if strong || inputCount >= 2 || stale { strongInput = true }
    }

    mutating func tick(at now: TimeInterval) -> Action {
        guard sessionReadyAt != nil else { return Action() }
        if let since = undecodableSince, now - since >= undecodableTimeout {
            undecodableSince = now
            return Action(requestKeyframe: true, restartReason: "undecodable video units")
        }
        if let probed = probedAt {
            guard now - probed >= probeGrace else { return Action() }
            probedAt = nil
            if firstInputAt != nil {
                firstInputAt = nil
                if strongInput {
                    inputCount = 0
                    strongInput = false
                    return Action(restartReason: "no video after input")
                }
                // Keep `inputCount == 1` so a second tap without frames escalates immediately
                return Action()
            }
            // Clear `lastFrameAt` so a sleeping phone with zero frames never loops idle restarts
            lastFrameAt = nil
            return Action(restartReason: "video stream went silent")
        }
        if let inputAt = firstInputAt, now - inputAt >= inputProbeDelay {
            probedAt = now
            return Action(requestKeyframe: true)
        }
        if let frameAt = lastFrameAt, now - frameAt >= idleProbeDelay {
            probedAt = now
            return Action(requestKeyframe: true)
        }
        return Action()
    }
}

/// The iPhone's screen through `dmb-hid --video`: the Device Hub stream,
/// which leaves the phone's status bar alone, unlike the capture path above.
final class DeviceHubSource: FrameSource {
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onStatus: ((String) -> Void)?
    var onDisconnected: (() -> Void)?
    /// The screen's size in pixels; the stream pads it
    var onScreenSize: ((CGSize) -> Void)?
    /// Video stopped arriving while the session stayed open; caller should restart `dmb-hid`
    var onVideoStall: ((String) -> Void)?
    let hid: HIDInput
    private let assemblerLock = NSLock()
    private let assembler = HEVCAssembler()
    private let livenessLock = NSLock()
    private var liveness = VideoLiveness()
    private var livenessTimer: Timer?
    private var stopped = false

    init(hid: HIDInput) { self.hid = hid }

    deinit { livenessTimer?.invalidate() }

    func start() {
        stopped = false
        onStatus?("Connecting to the iPhone…")
        hid.onScreenSize = { [weak self] in self?.onScreenSize?($0) }
        hid.onLocked = { [weak self] in self?.onStatus?("Unlock the iPhone to see it") }
        hid.onWaitingForUSB = { [weak self] in self?.onStatus?("Waiting for the iPhone (allow USB on Mac)…") }
        hid.onWillStart = { [weak self] in
            self?.assemblerLock.withLock { self?.assembler.reset() }
            self?.livenessLock.withLock { self?.liveness.resetForSession() }
        }
        hid.onStreamReady = { [weak self] in
            self?.livenessLock.withLock { self?.liveness.noteReady(at: ProcessInfo.processInfo.systemUptime) }
        }
        hid.onInputActivity = { [weak self] strong in
            self?.livenessLock.withLock {
                self?.liveness.noteInput(strong: strong, at: ProcessInfo.processInfo.systemUptime)
            }
        }
        hid.onDisconnected = { [weak self] in
            self?.assemblerLock.withLock { self?.assembler.reset() }
            self?.livenessLock.withLock { self?.liveness.resetForSession() }
            self?.onDisconnected?()
        }
        hid.onVideoFrame = { [weak self] unit in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard let sample = self.assemblerLock.withLock({ self.assembler.sampleBuffer(accessUnit: unit) }) else {
                let action = self.livenessLock.withLock { self.liveness.noteUndecodableUnit(at: now) }
                self.apply(action)
                return
            }
            self.livenessLock.withLock { self.liveness.noteFrame(at: now) }
            self.onFrame?(sample)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.livenessTimer?.invalidate()
            self.livenessTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self, !self.stopped else { return }
                let action = self.livenessLock.withLock {
                    self.liveness.tick(at: ProcessInfo.processInfo.systemUptime)
                }
                self.apply(action)
            }
        }
        do { try hid.start() } catch { onStatus?("Cannot start dmb-hid: \(error)") }
    }

    private func apply(_ action: VideoLiveness.Action) {
        guard action.requestKeyframe || action.restartReason != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            if action.requestKeyframe { self.hid.requestKeyframe() }
            if let reason = action.restartReason { self.onVideoStall?(reason) }
        }
    }

    func stop() {
        stopped = true
        DispatchQueue.main.async { [weak self] in
            self?.livenessTimer?.invalidate()
            self?.livenessTimer = nil
        }
        hid.stop()
    }
}
