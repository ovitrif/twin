import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// One phone's part of a capture
struct CapturePane {
    var side: PairSide
    /// The screen, in pixels, origin at zero
    var image: CIImage
    /// Where the pointer touches, 0 to 1 from the top left, and how strongly
    /// to draw it (1 while pressed, fading after release)
    var touch: CGPoint?
    var touchStrength: CGFloat = 0
    /// Relative long-side scale (1 for phones, smaller for a watch beside a phone)
    var scale: CGFloat = 1
    /// Optional per-pane corner rounding override (e.g. 0.5 for a round watch)
    var cornerRatio: CGFloat? = nil
}

/// Composes panes into one image the way the window shows them
final class CaptureRenderer {
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      .cacheIntermediates: false])
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    struct Style {
        /// Round each screen's corners by this share of its short side; 0 keeps them square
        var cornerRatio: CGFloat = 0
        var showTouches = true
        /// The phones on a soft background with a shadow, with a margin around them
        var framed = false
        /// What shows between and around the phones without `framed`; nil is transparent
        var background: CIColor? = .black
        var gapRatio: CGFloat = 12.0 / 900
    }

    /// The panes laid out as in the window, at the largest phone's resolution;
    /// the result's extent starts at zero
    func compose(_ panes: [CapturePane], style: Style) -> CIImage? {
        guard !panes.isEmpty else { return nil }
        let layout = CaptureLayout.make(screens: panes.map { $0.image.extent.size },
                                        scales: panes.map(\.scale),
                                        gapRatio: style.gapRatio)
        return compose(panes, layout: layout, style: style)
    }

    /// The panes into `layout`, whose size is the image's
    func compose(_ panes: [CapturePane], layout: CaptureLayout, style: Style) -> CIImage? {
        guard !panes.isEmpty, layout.rects.count == panes.count, layout.size.width > 0 else { return nil }
        let margin = style.framed ? (max(layout.size.width, layout.size.height) * 0.06).rounded() : 0
        let canvas = CGRect(x: 0, y: 0, width: layout.size.width + 2 * margin, height: layout.size.height + 2 * margin)
        var phones = CIImage.empty()
        var shapes = CIImage.empty()
        for (pane, rect) in zip(panes, layout.rects) {
            let rect = rect.offsetBy(dx: margin, dy: margin)
            let extent = pane.image.extent
            guard extent.width > 0, extent.height > 0 else { continue }
            var image = pane.image
                .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .transformed(by: CGAffineTransform(scaleX: rect.width / extent.width, y: rect.height / extent.height))
                .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
                .cropped(to: rect)
            if style.showTouches, let touch = pane.touch, pane.touchStrength > 0 {
                image = Self.touchDot(at: CGPoint(x: rect.minX + touch.x * rect.width,
                                                  y: rect.maxY - touch.y * rect.height),
                                      radius: (min(rect.width, rect.height) * 0.045).rounded(),
                                      strength: pane.touchStrength)
                    .cropped(to: rect)
                    .composited(over: image)
            }
            let cornerRatio = pane.cornerRatio ?? style.cornerRatio
            let radius = (min(rect.width, rect.height) * cornerRatio).rounded()
            let shape = Self.roundedRect(rect, radius: radius)
            if radius > 0 {
                let mask = CIFilter.blendWithMask()
                mask.inputImage = image
                mask.backgroundImage = CIImage.empty()
                mask.maskImage = shape
                image = mask.outputImage ?? image
            }
            phones = image.composited(over: phones)
            shapes = shape.composited(over: shapes)
        }
        var ground: CIImage
        if style.framed {
            ground = Self.backdrop(canvas)
            let shadow = CIFilter.gaussianBlur()
            shadow.inputImage = shapes.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.45),
            ]).transformed(by: CGAffineTransform(translationX: 0, y: -margin * 0.18))
            shadow.radius = Float(margin * 0.35)
            if let blurred = shadow.outputImage { ground = blurred.cropped(to: canvas).composited(over: ground) }
        } else if let background = style.background {
            ground = CIImage(color: background).cropped(to: canvas)
        } else {
            ground = CIImage.empty()
        }
        return phones.composited(over: ground).cropped(to: canvas)
    }

    static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CIImage {
        let shape = CIFilter.roundedRectangleGenerator()
        shape.extent = rect
        shape.radius = Float(radius)
        shape.color = .white
        return shape.outputImage?.cropped(to: rect) ?? CIImage(color: .white).cropped(to: rect)
    }

    /// The touch pointer the window shows (a gray dot with a white ring and a
    /// faint dark rim), drawn once per size
    private static var dots: [Int: CIImage] = [:]
    private static let dotLock = NSLock()

    static func touchDot(at center: CGPoint, radius: CGFloat, strength: CGFloat) -> CIImage {
        let size = max(4, Int(radius * 2))
        let dot: CIImage = dotLock.withLock {
            if let cached = dots[size] { return cached }
            let side = CGFloat(size)
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return .empty() }
            let line = max(1.5, side * 0.06)
            context.setFillColor(CGColor(gray: 0.5, alpha: 0.42))
            context.fillEllipse(in: CGRect(x: line, y: line, width: side - 2 * line, height: side - 2 * line))
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            context.setLineWidth(line)
            context.strokeEllipse(in: CGRect(x: line * 1.5, y: line * 1.5, width: side - 3 * line, height: side - 3 * line))
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.22))
            context.setLineWidth(line * 0.6)
            context.strokeEllipse(in: CGRect(x: line * 0.4, y: line * 0.4, width: side - line * 0.8, height: side - line * 0.8))
            let image = context.makeImage().map { CIImage(cgImage: $0) } ?? .empty()
            dots[size] = image
            return image
        }
        let alpha = max(0, min(1, strength))
        return dot
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
            .transformed(by: CGAffineTransform(translationX: center.x - CGFloat(size) / 2, y: center.y - CGFloat(size) / 2))
    }

    /// A quiet graphite gradient behind framed captures
    static func backdrop(_ rect: CGRect) -> CIImage {
        let gradient = CIFilter.linearGradient()
        gradient.point0 = CGPoint(x: rect.minX, y: rect.maxY)
        gradient.point1 = CGPoint(x: rect.maxX, y: rect.minY)
        gradient.color0 = CIColor(red: 0.20, green: 0.21, blue: 0.27)
        gradient.color1 = CIColor(red: 0.11, green: 0.11, blue: 0.14)
        return (gradient.outputImage ?? CIImage(color: .black)).cropped(to: rect)
    }

    /// PNG data, with transparency where nothing was drawn
    func png(_ image: CIImage) -> Data? {
        context.pngRepresentation(of: image, format: .RGBA8, colorSpace: colorSpace)
    }

    func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
    }

    /// Draws `image` scaled to fit `buffer`, centered on `fill`
    func render(_ image: CIImage, into buffer: CVPixelBuffer, fill: CIColor = .black) {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let extent = image.extent
        let scale = min(size.width / extent.width, size.height / extent.height)
        let width = extent.width * scale, height = extent.height * scale
        let placed = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: ((size.width - width) / 2).rounded(),
                                               y: ((size.height - height) / 2).rounded()))
        let frame = CGRect(origin: .zero, size: size)
        context.render(placed.composited(over: CIImage(color: fill).cropped(to: frame)), to: buffer,
                       bounds: frame, colorSpace: colorSpace)
    }
}
