import AVFoundation
import CoreImage

/// Writes composed frames to an H.264 MP4. Frames are timed by the Mac's
/// clock from the first one, minus any time spent paused. Not thread safe:
/// use it from one queue.
final class CaptureRecorder {
    let url: URL
    let size: CGSize
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var start: TimeInterval?
    private var pausedAt: TimeInterval?
    private var pausedTotal: TimeInterval = 0
    private var last = CMTime.invalid
    private(set) var frames = 0
    private let fps: Int

    init(url: URL, size: CGSize, fps: Int) throws {
        self.url = url
        self.size = size
        self.fps = fps
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // About 0.07 bits a pixel: sharp text without huge files
        let bitrate = Int(min(80_000_000, max(4_000_000, size.width * size.height * CGFloat(fps) * 0.07)))
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        guard writer.canAdd(input) else { throw CaptureError.encoder("the video encoder refused \(Int(size.width))×\(Int(size.height))") }
        writer.add(input)
        guard writer.startWriting() else {
            throw CaptureError.encoder(writer.error?.localizedDescription ?? "the video writer did not start")
        }
        writer.startSession(atSourceTime: .zero)
    }

    var isPaused: Bool { pausedAt != nil }

    /// Seconds recorded so far, pauses left out
    func elapsed(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        guard let start else { return 0 }
        return max(0, (pausedAt ?? now) - start - pausedTotal)
    }

    func pause(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if pausedAt == nil { pausedAt = now }
    }

    func resume(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let pausedAt { pausedTotal += now - pausedAt }
        pausedAt = nil
    }

    /// Adds a frame drawn by `draw` into a fresh buffer; skipped while paused
    /// or when the encoder is behind
    func append(now: TimeInterval = ProcessInfo.processInfo.systemUptime, draw: (CVPixelBuffer) -> Void) {
        guard pausedAt == nil, writer.status == .writing else { return }
        if start == nil { start = now }
        // On the frame grid, so players see a constant frame rate; a tick that
        // lands on the last frame's slot is skipped
        let time = CMTime(value: CMTimeValue((elapsed(now: now) * Double(fps)).rounded()), timescale: CMTimeScale(fps))
        guard last == .invalid || time > last, input.isReadyForMoreMediaData,
              let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
        draw(buffer)
        if adaptor.append(buffer, withPresentationTime: time) {
            last = time
            frames += 1
        }
    }

    /// Closes the file; `done` gets its URL, or the error, on any queue
    func finish(_ done: @escaping (Result<URL, Error>) -> Void) {
        guard writer.status == .writing else {
            done(.failure(writer.error ?? CaptureError.encoder("the recording did not start")))
            return
        }
        guard frames > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            done(.failure(CaptureError.noFrames))
            return
        }
        input.markAsFinished()
        // The last frame shows for one frame's time
        writer.endSession(atSourceTime: last + CMTime(value: 1, timescale: CMTimeScale(fps)))
        writer.finishWriting { [writer, url] in
            if writer.status == .completed { done(.success(url)) } else {
                done(.failure(writer.error ?? CaptureError.encoder("the recording could not be saved")))
            }
        }
    }

    /// Stops without keeping the file
    func cancel() {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: url)
    }
}

enum CaptureError: LocalizedError, Equatable {
    case noPhone(String)
    case noFrames
    case encoder(String)
    case busy(String)
    case notRecording

    var errorDescription: String? {
        switch self {
        case .noPhone(let text): return text
        case .noFrames: return "No frames came from the phone, so nothing was saved"
        case .encoder(let text): return text
        case .busy(let text): return text
        case .notRecording: return "Nothing is recording"
        }
    }
}
