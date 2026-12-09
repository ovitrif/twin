import AppKit

// Screenshots and recordings of a mirror window, made from the frames its
// panes already show: no screen recording, no adb or iOS capture tools.

/// What a capture takes: both phones as the window shows them, or one
enum CaptureTarget: String, CaseIterable {
    case both, android, iphone

    /// `both`, `android` (or `pixel`) and `iphone`, as the bar and `twin` name them
    init?(argument: String) {
        switch argument.lowercased() {
        case "both": self = .both
        case "android", "pixel": self = .android
        case "iphone": self = .iphone
        default: return nil
        }
    }

    /// The panes this target takes from those the window shows, left to right
    func sides(from shown: [PairSide]) -> [PairSide] {
        switch self {
        case .both: return shown
        case .android: return shown.filter { $0 == .android }
        case .iphone: return shown.filter { $0 == .iphone }
        }
    }
}

/// Capture settings, kept between launches
struct CaptureSettings {
    static let defaultFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Downloads/qa", isDirectory: true)

    var showTouches = true
    /// The phones on a soft background with the window's shadow, instead of on black
    var framed = false
    var folder = CaptureSettings.defaultFolder
    var fps = 60

    private static let keys = (touches: "captureShowTouches", framed: "captureFramed",
                               folder: "captureFolder", fps: "captureFPS")

    static func load(_ defaults: UserDefaults = .standard) -> CaptureSettings {
        var settings = CaptureSettings()
        if defaults.object(forKey: keys.touches) != nil { settings.showTouches = defaults.bool(forKey: keys.touches) }
        settings.framed = defaults.bool(forKey: keys.framed)
        if let path = defaults.string(forKey: keys.folder), !path.isEmpty {
            settings.folder = URL(fileURLWithPath: path, isDirectory: true)
        }
        let fps = defaults.integer(forKey: keys.fps)
        if fps == 30 || fps == 60 { settings.fps = fps }
        return settings
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(showTouches, forKey: Self.keys.touches)
        defaults.set(framed, forKey: Self.keys.framed)
        defaults.set(folder.path, forKey: Self.keys.folder)
        defaults.set(fps, forKey: Self.keys.fps)
    }

    /// Today's folder inside the capture folder: `~/Downloads/qa/2026-12-01`
    func dayFolder(_ date: Date = Date()) -> URL {
        folder.appendingPathComponent(CaptureNames.day.string(from: date), isDirectory: true)
    }
}

enum CaptureNames {
    static let day: DateFormatter = formatter("yyyy-MM-dd")
    static let time: DateFormatter = formatter("HH.mm.ss")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    /// `20.31.05 both.mp4` in `folder`, with ` 2`, ` 3`… when that name is taken
    static func file(in folder: URL, target: CaptureTarget, ext: String, date: Date = Date(),
                     exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let base = "\(time.string(from: date)) \(target.rawValue)"
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while exists(url) {
            url = folder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// A path with the home folder as `~`
    static func short(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

/// Where each phone sits in a capture: as in the window, every phone's long
/// side the same length, a gap apart, centered on the tallest
struct CaptureLayout: Equatable {
    var size: CGSize
    /// Each phone's rectangle, origin at the bottom left (Core Image's)
    var rects: [CGRect]

    /// `screens` are the phones' screens in pixels, left to right. Each long
    /// side becomes the longest of them, so no phone is scaled down; `gapRatio`
    /// is the window's gap over its phones' long side.
    static func make(screens: [CGSize], scales: [CGFloat] = [], gapRatio: CGFloat) -> CaptureLayout {
        let long = screens.map { max($0.width, $0.height) }.max() ?? 0
        guard long > 0 else { return CaptureLayout(size: .zero, rects: []) }
        let sizes = screens.enumerated().map { index, screen -> CGSize in
            let paneScale = index < scales.count ? scales[index] : 1
            let scale = (long * paneScale) / max(screen.width, screen.height)
            return CGSize(width: (screen.width * scale).rounded(), height: (screen.height * scale).rounded())
        }
        let gap = screens.count > 1 ? (long * gapRatio).rounded() : 0
        let width = sizes.map(\.width).reduce(0, +) + gap * CGFloat(max(0, sizes.count - 1))
        let height = sizes.map(\.height).max() ?? 0
        var x: CGFloat = 0
        var rects: [CGRect] = []
        for size in sizes {
            rects.append(CGRect(x: x, y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height))
            x += size.width + gap
        }
        return CaptureLayout(size: CGSize(width: width, height: height), rects: rects)
    }

    /// This layout scaled by `scale` about the origin
    func scaled(_ scale: CGFloat) -> CaptureLayout {
        CaptureLayout(size: CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded()),
                      rects: rects.map { CGRect(x: $0.minX * scale, y: $0.minY * scale,
                                                width: $0.width * scale, height: $0.height * scale) })
    }
}

/// A video's frame size: the composition's, made even and scaled down only
/// past what the H.264 encoder takes (4096 a side, level 5.2's 9.4 million pixels)
func videoSize(for size: CGSize, maxSide: CGFloat = 4096, maxPixels: CGFloat = 9_437_184) -> CGSize {
    guard size.width > 0, size.height > 0 else { return .zero }
    let scale = min(1, maxSide / size.width, maxSide / size.height, (maxPixels / (size.width * size.height)).squareRoot())
    func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded(.down) * 2) }
    return CGSize(width: even(size.width), height: even(size.height))
}
