import AppKit
import Testing
@testable import MirrorUI

@MainActor @Test func aPairTooNarrowForItsGapFitsNothingRatherThanLessThanNothing() {
    let pair = PairView(frame: .zero)
    pair.gap = 12
    #expect(pair.long(fitting: CGSize(width: 5, height: 600)) == 0)
    #expect(pair.long(fitting: .zero) == 0)
    let long = pair.long(fitting: CGSize(width: 1000, height: 600))
    #expect(long > 0 && long <= 600)
    #expect(pair.size(forLong: long).width <= 1000)
}

@Test func disconnectingAndroidInPairCollapsesToIPhoneAndRestoresOnReconnect() {
    var state = PairPaneState(hasIPhone: true)
    #expect(state.layout() == .init(showsAndroid: true, showsIPhone: true, shouldTerminate: false))

    state.setConnected(.android, false)
    #expect(state.layout() == .init(showsAndroid: false, showsIPhone: true, shouldTerminate: false))

    state.setConnected(.android, true)
    #expect(state.layout() == .init(showsAndroid: true, showsIPhone: true, shouldTerminate: false))
}

@Test func disconnectingIPhoneInPairCollapsesToAndroidAndRestoresOnReconnect() {
    var state = PairPaneState(hasIPhone: true)
    state.setConnected(.iphone, false)
    #expect(state.layout() == .init(showsAndroid: true, showsIPhone: false, shouldTerminate: false))

    state.setConnected(.iphone, true)
    #expect(state.layout() == .init(showsAndroid: true, showsIPhone: true, shouldTerminate: false))
}

@Test func hidingTheOnlyConnectedPhoneClosesThePair() {
    var state = PairPaneState(hasIPhone: true)
    state.setConnected(.android, false)
    let layout = state.setUserVisible(.iphone, false)
    #expect(layout.shouldTerminate)
}

@Test func reconnectingAUserHiddenPhoneStaysHidden() {
    var state = PairPaneState(hasIPhone: true)
    _ = state.setUserVisible(.android, false)
    state.setConnected(.android, false)
    state.setConnected(.android, true)
    #expect(state.layout() == .init(showsAndroid: false, showsIPhone: true, shouldTerminate: false))
}

@Test func disconnectingAllPhonesKeepsOneCleanWaitingPane() {
    var pair = PairPaneState(hasIPhone: true)
    pair.setConnected(.android, false)
    pair.setConnected(.iphone, false)
    let bothDown = pair.layout()
    #expect(!bothDown.shouldTerminate)
    #expect(!bothDown.showsAndroid && bothDown.showsIPhone)
    #expect(bothDown.iphoneStatus == "Phones disconnected\nWaiting to reconnect…")

    var single = PairPaneState(hasIPhone: false, androidTitle: "Pixel")
    single.setConnected(.android, false)
    let singleDown = single.layout()
    #expect(!singleDown.shouldTerminate)
    #expect(singleDown.showsAndroid && !singleDown.showsIPhone)
    #expect(singleDown.androidStatus == "Pixel disconnected\nWaiting to reconnect…")
}

@MainActor @Test func roundWatchOptionParsesAndSizesSquareCircularFrame() {
    let options = PairOptions(["--serial", "192.168.1.44:37123", "--round", "--height", "400"])
    #expect(options.round)
    #expect(options.height == 400)

    let pair = PairView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    pair.showsIPhone = false
    pair.androidAspect = 1.0
    pair.cornerRatio = 0.5
    #expect(pair.size(forLong: 400) == CGSize(width: 400, height: 400))
    pair.layoutSubtreeIfNeeded()
    #expect(pair.android.cornerRadius == 200)
    #expect(pair.android.layer?.cornerCurve == .circular)
}

@MainActor @Test func phoneAndWatchSideBySideKeepsWatchScaledAndCircular() {
    let options = PairOptions(["--serial", "pixel", "--second-serial", "watch", "--second-round", "--second-scale", "0.4"])
    #expect(options.hasIPhone)
    #expect(options.secondSerial == "watch")
    #expect(options.secondRound)
    #expect(abs(options.secondScale - 0.4) < 0.001)

    let pair = PairView(frame: .zero)
    pair.showsAndroid = true
    pair.showsIPhone = true
    pair.androidAspect = 0.45
    pair.iphoneAspect = 1.0
    pair.gap = 12
    pair.cornerRatio = 0.14
    pair.rightCornerRatio = 0.5
    pair.rightScale = 0.4

    let size = pair.size(forLong: 1000)
    #expect(size == CGSize(width: 862, height: 1000))
    pair.frame = NSRect(origin: .zero, size: size)
    pair.layoutSubtreeIfNeeded()
    #expect(pair.android.frame.size == CGSize(width: 450, height: 1000))
    #expect(pair.iphone.frame.size == CGSize(width: 400, height: 400))
    #expect(pair.iphone.frame.midY == pair.android.frame.midY)
    #expect(pair.android.layer?.cornerCurve == .continuous)
    #expect(pair.iphone.layer?.cornerCurve == .circular)
}
