import Foundation
import Testing
@testable import MirrorUI

@Test func aMotionJPEGBufferKeepsTheNewestFrameAndHasACap() {
    var buffer = Data([1, 0xFF, 0xD8, 2, 0xFF, 0xD9, 0xFF, 0xD8, 3, 0xFF, 0xD9, 0xFF, 0xD8, 4])
    #expect(MJPEGSource.takeLatestJPEG(&buffer) == Data([0xFF, 0xD8, 3, 0xFF, 0xD9]))
    #expect(buffer == Data([0xFF, 0xD8, 4]))  // the next frame's start
    // A stream that never ends a frame stops growing at the cap
    var junk = Data(repeating: 7, count: 101)
    #expect(MJPEGSource.takeLatestJPEG(&junk, limit: 100) == nil)
    #expect(junk.isEmpty)
}

@Test func aStoppedMotionJPEGStreamNeverStartsAgain() {
    let source = MJPEGSource(url: URL(string: "http://127.0.0.1:9/")!)
    var statuses: [String] = []
    source.onStatus = { statuses.append($0) }
    source.stop()
    source.start()  // as the retry after a dropped stream does
    #expect(statuses.isEmpty)
}

@Test func videoLivenessRecoversFrozenStreamAfterInputFollowingSilence() {
    var liveness = VideoLiveness(inputProbeDelay: 1.5, staleSilenceThreshold: 65, idleProbeDelay: 90, probeGrace: 2.5)
    liveness.noteReady(at: 0)
    liveness.noteFrame(at: 10)

    // Phone goes silent for > 65s (e.g. auto-lock/unlock while HID stays alive), then user or agent taps once
    liveness.noteInput(strong: false, at: 80)
    #expect(liveness.tick(at: 81.0) == .init())
    // At +1.5s: probes with a keyframe request first
    #expect(liveness.tick(at: 81.5) == .init(requestKeyframe: true))
    // Still waiting during probe grace
    #expect(liveness.tick(at: 83.5) == .init())
    // Past probe grace with zero frames: restarts dmb-hid cleanly
    #expect(liveness.tick(at: 84.0) == .init(restartReason: "no video after input"))
}

@Test func videoLivenessDoesNotRestartOnHealthyStaticSingleTap() {
    var liveness = VideoLiveness(inputProbeDelay: 1.5, staleSilenceThreshold: 65, idleProbeDelay: 90, probeGrace: 2.5)
    liveness.noteReady(at: 0)
    liveness.noteFrame(at: 10)

    // Single stationary tap on a recently-active screen probes with FIR, then stays calm even if no frame comes
    liveness.noteInput(strong: false, at: 15)
    #expect(liveness.tick(at: 16.5) == .init(requestKeyframe: true))
    #expect(liveness.tick(at: 19.0) == .init())

    // A second tap without any frame escalates and restarts
    liveness.noteInput(strong: false, at: 20)
    #expect(liveness.tick(at: 21.5) == .init(requestKeyframe: true))
    #expect(liveness.tick(at: 24.0) == .init(restartReason: "no video after input"))
}

@Test func videoLivenessCancelsProbeWhenKeyframeReplyArrives() {
    var liveness = VideoLiveness(inputProbeDelay: 1.5, staleSilenceThreshold: 65, idleProbeDelay: 90, probeGrace: 2.5)
    liveness.noteReady(at: 0)
    liveness.noteFrame(at: 10)

    liveness.noteInput(strong: true, at: 20)
    #expect(liveness.tick(at: 21.5) == .init(requestKeyframe: true))
    // Live encoder answers FIR -> clears pending input and probe
    liveness.noteFrame(at: 21.7)
    #expect(liveness.tick(at: 25.0) == .init())
}

@Test func videoLivenessProbesIdleSilenceOnceWithoutLoopingWhileAsleep() {
    var liveness = VideoLiveness(inputProbeDelay: 1.5, staleSilenceThreshold: 65, idleProbeDelay: 90, probeGrace: 2.5)
    liveness.noteReady(at: 0)
    liveness.noteFrame(at: 10)

    #expect(liveness.tick(at: 99.0) == .init())
    #expect(liveness.tick(at: 100.0) == .init(requestKeyframe: true))
    #expect(liveness.tick(at: 102.5) == .init(restartReason: "video stream went silent"))

    // Restarted session while phone is asleep produces 0 frames -> never loops idle restarts
    liveness.resetForSession()
    liveness.noteReady(at: 104.0)
    #expect(liveness.tick(at: 300.0) == .init())

    // Yet as soon as input arrives on the asleep/silent session, it probes and recovers
    liveness.noteInput(strong: false, at: 310.0)
    #expect(liveness.tick(at: 311.5) == .init(requestKeyframe: true))
    #expect(liveness.tick(at: 314.0) == .init(restartReason: "no video after input"))
}

@Test func videoLivenessRecoversFromUndecodableUnits() {
    var liveness = VideoLiveness(undecodableTimeout: 3.0)
    liveness.noteReady(at: 0)
    #expect(liveness.noteUndecodableUnit(at: 10.0) == .init(requestKeyframe: true))
    #expect(liveness.noteUndecodableUnit(at: 12.0) == .init(requestKeyframe: true))
    #expect(liveness.noteUndecodableUnit(at: 13.0) == .init(requestKeyframe: true, restartReason: "undecodable video units"))
}
