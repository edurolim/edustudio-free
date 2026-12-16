import AppKit
import AVFoundation
import CoreImage

let gradientPresets: [(name: String, from: String, to: String)] = [
    ("Violeta", "#4776E6", "#8E54E9"),
    ("Pôr do sol", "#FF7E5F", "#FEB47B"),
    ("Oceano", "#0F2027", "#2C5364"),
    ("Menta", "#11998E", "#38EF7D"),
    ("Rosa", "#EE0979", "#FF6A00"),
    ("Noite", "#141E30", "#243B55"),
    ("Céu", "#56CCF2", "#2F80ED"),
    ("Grafite", "#232526", "#414345"),
]

func ciColor(_ hex: String, alpha: Double = 1) -> CIColor {
    let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return CIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                   blue: CGFloat(value & 255) / 255, alpha: CGFloat(alpha))
}

/// Draws one output frame. Core Image has its origin at the bottom-left,
/// project coordinates at the top-left.
final class Renderer {
    let project: Project
    let motion: MotionTrack
    let size: CGSize
    let sourceSize: CGSize
    private let background: CIImage
    private let cursor: CIImage
    /// Caption pictures by text. Frames are rendered from several threads.
    private var captionImages: [String: CIImage] = [:]
    private let captionLock = NSLock()

    /// Height of the arrow drawn by `makeCursor`, in its own pixels.
    private static let cursorPixels = 256.0

    init(project: Project, sourceSize: CGSize, size: CGSize) {
        self.project = project
        self.sourceSize = sourceSize
        self.size = size
        self.motion = MotionTrack(project: project)
        self.background = Renderer.makeBackground(style: project.style, size: size)
        self.cursor = Renderer.makeCursor()
    }

    static func outputSize(style: Style, source: CGSize, height: Int) -> CGSize {
        let ratio = style.aspect.ratio ?? Double(source.width / source.height)
        // "height" means the short side, so 1080p vertical is 1080x1920.
        let short = Double(height)
        let w = ratio >= 1 ? short * ratio : short
        let h = ratio >= 1 ? short : short / ratio
        return CGSize(width: (Int(w) / 2) * 2, height: (Int(h) / 2) * 2)
    }

    /// Where everything goes in one frame.
    private struct Layout {
        var screenArea: CGRect
        /// Where the whole recording is drawn.
        var rect: CGRect
        /// The part of it that shows. Smaller than `rect` when cropped for a vertical video.
        var window: CGRect
        var camera: CGRect
        var cameraRadius: CGFloat
        var cameraShadow: Double
    }

    private func layout(_ state: FrameState, showCamera: Bool) -> Layout {
        let style = project.style
        let canvas = CGRect(origin: .zero, size: size)
        let zoom = CGFloat(state.zoom)
        // 0 while zoomed out, 1 when fully zoomed.
        let raw = min(max((zoom - 1) / 0.3, 0), 1)
        let amount = raw * raw * (3 - 2 * raw)

        var screenArea = canvas
        var camera = overlayRect(zoomAmount: amount)
        var radius = min(camera.width, camera.height) * CGFloat(style.cameraRadius)
        var shadow = 0.4

        if showCamera && style.cameraLayout == .split {
            let side: CGRect
            let main: CGRect
            if size.width >= size.height {
                let w = size.width * CGFloat(style.splitRatio)
                main = CGRect(x: 0, y: 0, width: w, height: size.height)
                side = CGRect(x: w, y: 0, width: size.width - w, height: size.height)
            } else {
                let h = size.height * CGFloat(style.splitRatio)
                main = CGRect(x: 0, y: size.height - h, width: size.width, height: h)
                side = CGRect(x: 0, y: 0, width: size.width, height: size.height - h)
            }
            // While zoomed the screen takes the whole frame and the camera floats over it.
            screenArea = mix(main, canvas, amount)
            camera = mix(side, camera, amount)
            radius *= amount
            shadow *= Double(amount)
        }

        // Phones are narrow: keep the side margins small in Reels.
        let reels = size.height > size.width * 1.5
        let pad = CGFloat(style.padding) * min(screenArea.width, screenArea.height) * (reels ? 0.35 : 0.75)
        let inner = screenArea.insetBy(dx: pad, dy: pad)
        let fit = min(inner.width / sourceSize.width, inner.height / sourceSize.height)
        let base = CGRect(x: inner.midX - sourceSize.width * fit / 2, y: inner.midY - sourceSize.height * fit / 2,
                          width: sourceSize.width * fit, height: sourceSize.height * fit)
        let middle = CGPoint(x: screenArea.midX, y: screenArea.midY)
        // Only the recording grows; the background stays put.
        var rect = zoomedRect(state, base: base, inner: inner, center: middle)
        var window = rect

        // In square and vertical videos the recording would be tiny, so it is made taller
        // and cropped at the sides, following the mouse.
        // Reels: with a camera below, the whole recording shows; alone, it fills the screen.
        let automatic = reels ? (showCamera ? 0 : 1) : 0.5
        let fillAmount = size.height >= size.width ? CGFloat(style.verticalFill ?? automatic) : 0
        let height = base.height + max(0, inner.height - base.height) * fillAmount
        if height > base.height + 1 {
            let width = height * sourceSize.width / sourceSize.height
            let cardWidth = min(width, inner.width)
            let card = CGRect(x: inner.midX - cardWidth / 2, y: inner.midY - height / 2, width: cardWidth, height: height)
            // A recording cropped to fill Reels is already magnified: zoom in much less,
            // or words get cut at the sides.
            var close = state
            if reels { close.zoom = 1 + (state.zoom - 1) * Double(1 - 0.75 * fillAmount) }
            let grown = zoomedRect(close, base: card, inner: inner, center: middle)
            let visible = min(grown.width, screenArea.width)
            window = CGRect(x: middle.x - visible / 2, y: grown.minY, width: visible, height: grown.height)
            let full = width * CGFloat(close.zoom)
            let x = min(max(window.midX - CGFloat(state.panX) * full, window.maxX - full), window.minX)
            rect = CGRect(x: x, y: window.minY, width: full, height: window.height)
        }
        return Layout(screenArea: screenArea, rect: rect, window: window, camera: camera,
                      cameraRadius: radius, cameraShadow: shadow)
    }

    private func mix(_ a: CGRect, _ b: CGRect, _ amount: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * amount, y: a.minY + (b.minY - a.minY) * amount,
               width: a.width + (b.width - a.width) * amount, height: a.height + (b.height - a.height) * amount)
    }

    private func overlayRect(zoomAmount: CGFloat) -> CGRect {
        let style = project.style
        let shrink = 1 - zoomAmount * CGFloat(1 - style.cameraZoomScale)
        let short = min(size.width, size.height)
        let height = short * CGFloat(style.cameraSize) * shrink
        let width = height * CGFloat(style.cameraAspect)
        let margin = short * 0.035
        let x = margin + CGFloat(style.cameraX) * (size.width - width - margin * 2)
        let y = margin + CGFloat(1 - style.cameraY) * (size.height - height - margin * 2)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func frame(at t: Double, screen: CIImage, camera: CIImage?) -> CIImage {
        let style = project.style
        let state = motion.state(at: t)
        let canvas = CGRect(origin: .zero, size: size)
        let showCamera = camera != nil && style.cameraLayout != .hidden
        var screen = screen
        if let c = project.crop, c.count == 4 {
            let full = screen.extent
            screen = screen.cropped(to: CGRect(x: full.minX + CGFloat(c[0]) * full.width,
                                               y: full.maxY - CGFloat(c[1] + c[3]) * full.height,
                                               width: CGFloat(c[2]) * full.width, height: CGFloat(c[3]) * full.height))
        }
        let now = layout(state, showCamera: showCamera)
        let screenArea = now.screenArea
        let rect = now.rect
        let window = now.window
        let radius = CGFloat(style.cornerRadius) * size.height / 1080 * CGFloat(state.zoom)

        var scene = background.cropped(to: screenArea)
        if style.shadow > 0 && style.padding > 0 {
            scene = shadow(for: window, radius: radius, strength: style.shadow).composited(over: scene)
        }

        let scale = rect.width / screen.extent.width
        let placed = screen
            .transformed(by: CGAffineTransform(translationX: -screen.extent.minX, y: -screen.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: rect.height / screen.extent.height), highQualityDownsample: true)
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        let before = layout(motion.state(at: t - 1.0 / 60), showCamera: showCamera).rect
        // Blur before rounding, so the recording stays fully opaque.
        scene = rounded(motionBlurred(placed, from: before, to: rect), in: window, radius: radius).composited(over: scene)

        if !style.hideCursor {
            let tip = CGPoint(x: rect.minX + CGFloat(state.cursorX) * rect.width,
                              y: rect.maxY - CGFloat(state.cursorY) * rect.height)
            // Size in screen points, so it grows together with the zoom.
            let pointScale = rect.width / CGFloat(max(project.pointWidth, 1))
            var pointer = clickMarks(at: t, in: rect, pointScale: pointScale)
            let height = CGFloat(style.cursorSize) * pointScale
            let s = height / CGFloat(Renderer.cursorPixels)
            let arrow = cursor.transformed(by: CGAffineTransform(scaleX: s, y: s), highQualityDownsample: true)
            let hot = CGPoint(x: arrow.extent.width * 0.12, y: arrow.extent.height * 0.94)
            pointer = arrow.transformed(by: CGAffineTransform(translationX: tip.x - hot.x, y: tip.y - hot.y))
                .composited(over: pointer)
            // In a cropped video the cursor must not spill onto the background.
            if window != rect { pointer = pointer.cropped(to: window) }
            scene = pointer.composited(over: scene)
        }
        scene = scene.cropped(to: screenArea)

        // The background fills whatever neither screen nor camera covers during a transition.
        var output = scene.composited(over: background.cropped(to: canvas))
        if showCamera, let camera = camera {
            var picture = rounded(fill(camera, into: now.camera, mirror: style.cameraMirror),
                                  in: now.camera, radius: now.cameraRadius)
            if now.cameraShadow > 0.01 {
                picture = picture.composited(over: shadow(for: now.camera, radius: now.cameraRadius, strength: now.cameraShadow))
            }
            output = picture.composited(over: output)
        }
        if style.hideCaptions != true,
           let caption = project.captions?.first(where: { t >= $0.start && t < $0.end }), !caption.text.isEmpty {
            output = captionImage(caption.text).composited(over: output)
        }
        return output.cropped(to: canvas)
    }

    /// White bold text on a dark box, already placed on the frame.
    private func captionImage(_ text: String) -> CIImage {
        captionLock.lock()
        defer { captionLock.unlock() }
        if let ready = captionImages[text] { return ready }

        let style = project.style
        let fontSize = min(size.width, size.height) * CGFloat(style.captionSize ?? 0.048)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ])
        // Break into lines that fit the frame.
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let maxWidth = size.width * (size.width > size.height ? 0.7 : 0.82)
        var lines: [(line: CTLine, width: CGFloat)] = []
        var start = 0
        while start < attributed.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(maxWidth)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            lines.append((line, CGFloat(width)))
            start += count
        }

        let lineHeight = fontSize * 1.25
        let pad = fontSize * 0.5
        let box = CGSize(width: ceil((lines.map(\.width).max() ?? 0) + pad * 2),
                         height: ceil(lineHeight * CGFloat(lines.count) + pad * 0.6))
        guard let context = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .empty() }
        context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: fontSize * 0.32,
                               cornerHeight: fontSize * 0.32, transform: nil))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.74))
        context.fillPath()
        for (i, item) in lines.enumerated() {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(item.line, &ascent, &descent, nil)
            let top = box.height - pad * 0.3 - lineHeight * CGFloat(i)
            context.textPosition = CGPoint(x: (box.width - item.width) / 2,
                                           y: top - (lineHeight - ascent - descent) / 2 - ascent)
            CTLineDraw(item.line, context)
        }
        guard let cg = context.makeImage() else { return .empty() }

        // Above the phone buttons on vertical videos, near the bottom edge otherwise.
        let position = CGFloat(style.captionY ?? (size.height > size.width ? 0.76 : 0.9))
        let y = min(max(size.height * (1 - position) - box.height / 2, 8), size.height - box.height - 8)
        let image = CIImage(cgImage: cg).transformed(by: CGAffineTransform(
            translationX: ((size.width - box.width) / 2).rounded(), y: y.rounded()))
        captionImages[text] = image
        return image
    }

    /// Where the recording sits for a given zoom. It scales around the focus point, but never
    /// pulls its edge further in than the margin it has when zoomed out.
    private func zoomedRect(_ state: FrameState, base: CGRect, inner: CGRect, center: CGPoint) -> CGRect {
        let zoom = CGFloat(state.zoom)
        let width = base.width * zoom
        let height = base.height * zoom
        func place(_ wanted: CGFloat, length: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
            // Smaller than the space: stay centered.
            guard length > high - low else { return (low + high - length) / 2 }
            return min(max(wanted, high - length), low)
        }
        return CGRect(
            x: place(center.x - CGFloat(state.centerX) * width, length: width, low: inner.minX, high: inner.maxX),
            y: place(center.y - CGFloat(1 - state.centerY) * height, length: height, low: inner.minY, high: inner.maxY),
            width: width, height: height)
    }

    /// Motion blur while the recording is moving fast: averages the positions it passes
    /// through during half a frame. (CIMotionBlur shifts the colours of dark screens.)
    private func motionBlurred(_ image: CIImage, from: CGRect, to: CGRect) -> CIImage {
        let distance = hypot(to.midX - from.midX, to.midY - from.midY) + abs(to.width - from.width) / 4
        guard distance > 3 * size.height / 1080 else { return image }
        let samples = 8
        let source = image.clampedToExtent()
        var result = image
        for i in 1..<samples {
            let a = CGFloat(i) / CGFloat(samples) * 0.5
            let scale = 1 + (from.width / to.width - 1) * a
            let x = to.minX + (from.minX - to.minX) * a
            let y = to.minY + (from.minY - to.minY) * a
            let move = CGAffineTransform(translationX: x, y: y)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -to.minX, y: -to.minY)
            result = result.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: source.transformed(by: move).cropped(to: image.extent),
                kCIInputTimeKey: 1.0 / Double(i + 1),
            ]).cropped(to: image.extent)
        }
        return result
    }

    private func fill(_ image: CIImage, into rect: CGRect, mirror: Bool) -> CIImage {
        var source = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if mirror {
            source = source.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: image.extent.width, y: 0))
        }
        let s = max(rect.width / image.extent.width, rect.height / image.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: s, y: s), highQualityDownsample: true)
        return scaled.transformed(by: CGAffineTransform(translationX: rect.midX - scaled.extent.width / 2,
                                                        y: rect.midY - scaled.extent.height / 2))
            .cropped(to: rect)
    }

    private func roundedShape(_ rect: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
        let filter = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: rect),
            "inputRadius": max(0, min(radius, min(rect.width, rect.height) / 2)),
            "inputColor": color,
        ])
        return filter?.outputImage ?? CIImage(color: color).cropped(to: rect)
    }

    private func rounded(_ image: CIImage, in rect: CGRect, radius: CGFloat) -> CIImage {
        guard radius > 0.5 else { return image.cropped(to: rect) }
        return image.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: roundedShape(rect, radius: radius, color: .white),
        ]).cropped(to: rect)
    }

    private func shadow(for rect: CGRect, radius: CGFloat, strength: Double) -> CIImage {
        let unit = size.height / 1080
        let offset = rect.offsetBy(dx: 12 * unit, dy: -18 * unit)
        return roundedShape(offset, radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(strength)))
            .applyingGaussianBlur(sigma: Double(20 * unit))
    }

    private func clickMarks(at t: Double, in rect: CGRect, pointScale: CGFloat) -> CIImage {
        var result = CIImage.empty()
        let effect = project.style.clickEffect
        guard effect != .none else { return result }
        let length = 0.45
        for click in project.clicks where t >= click.down && t < click.down + length {
            let p = (t - click.down) / length
            let r = CGFloat(8 + 28 * p) * pointScale
            let center = CGPoint(x: rect.minX + CGFloat(click.x) * rect.width, y: rect.maxY - CGFloat(click.y) * rect.height)
            let box = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            var mark = roundedShape(box, radius: r, color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(0.55 * (1 - p))))
            if effect == .ripple {
                let hole = box.insetBy(dx: r * 0.2, dy: r * 0.2)
                mark = mark.applyingFilter("CISourceOutCompositing", parameters: [
                    kCIInputBackgroundImageKey: roundedShape(hole, radius: hole.width / 2, color: .white)
                ])
            }
            result = mark.composited(over: result)
        }
        return result
    }

    private static func makeBackground(style: Style, size: CGSize) -> CIImage {
        // Larger than the canvas so zooming never reveals an edge.
        let area = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
        switch style.background {
        case .color:
            return CIImage(color: ciColor(style.colorHex)).cropped(to: area)
        case .image:
            if let path = style.imagePath, let image = CIImage(contentsOf: URL(fileURLWithPath: path)) {
                let s = max(area.width / image.extent.width, area.height / image.extent.height)
                var scaled = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
                scaled = scaled.transformed(by: CGAffineTransform(translationX: area.midX - scaled.extent.midX,
                                                                  y: area.midY - scaled.extent.midY))
                if style.backgroundBlur > 0 {
                    scaled = scaled.clampedToExtent().applyingGaussianBlur(sigma: style.backgroundBlur * Double(size.height) / 270)
                }
                return flatten(scaled.cropped(to: area))
            }
            fallthrough
        case .gradient:
            let preset = gradientPresets[min(max(style.gradientIndex, 0), gradientPresets.count - 1)]
            let filter = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: size.height),
                "inputPoint1": CIVector(x: size.width, y: 0),
                "inputColor0": ciColor(preset.from),
                "inputColor1": ciColor(preset.to),
            ])
            return (filter?.outputImage ?? CIImage(color: ciColor(preset.from))).cropped(to: area)
        }
    }

    /// Renders once so a blurred wallpaper is not recomputed on every frame.
    private static func flatten(_ image: CIImage) -> CIImage {
        guard let cg = CIContext().createCGImage(image, from: image.extent) else { return image }
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: image.extent.minX, y: image.extent.minY))
    }

    private static func makeCursor() -> CIImage {
        let side = Int(cursorPixels)
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let s = CGFloat(side)
        // macOS-style arrow, tip at (0.12, 0.94).
        let points: [(CGFloat, CGFloat)] = [(0.12, 0.94), (0.12, 0.17), (0.30, 0.34), (0.43, 0.05),
                                            (0.58, 0.115), (0.455, 0.40), (0.70, 0.40)]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: points[0].0 * s, y: points[0].1 * s))
        for p in points.dropFirst() { path.addLine(to: CGPoint(x: p.0 * s, y: p.1 * s)) }
        path.closeSubpath()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 14,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.4))
        context.addPath(path)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.addPath(path)
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(s * 0.045)
        context.setLineJoin(.round)
        context.strokePath()
        return CIImage(cgImage: context.makeImage()!)
    }
}
