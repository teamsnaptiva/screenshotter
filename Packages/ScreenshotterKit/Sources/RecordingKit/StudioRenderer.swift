import AnnotationKit
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Metal
import os

/// Draws studio frames: background, zoomed screen, pointer, click ripples, keystrokes and the camera bubble.
///
/// The same renderer feeds the editor preview and every export, so what the user sees is what gets exported. It is
/// immutable after creation (a new renderer is made when the edit changes) and safe to use from any thread.
public final class StudioRenderer: @unchecked Sendable {
    public let manifest: StudioManifest
    public let edit: StudioEdit
    public let layout: StudioLayout
    public let cursorTrack: CursorTrack
    /// The kept parts of the recording, in playback order (source seconds).
    public let keptRanges: [ClosedRange<Double>]

    private let clicks: [RecordingEvent]
    private let keys: [RecordingEvent]
    private let cursorChanges: [RecordingEvent]
    private let sprites: [String: (image: CIImage, sprite: CursorSprite)]
    private let fallbackCursor: (image: CIImage, sprite: CursorSprite)?
    private let background: CIImage
    /// Alpha mask of the screen's rounded corners, or nil for square corners.
    private let screenMask: CIImage?
    private let context: CIContext
    private let badgeCache = OSAllocatedUnfairLock(initialState: [String: CIImage]())

    /// Whether this Mac has a GPU that Core Image can use.
    public static let hasUsableGPU: Bool = {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return !device.architecture.name.isEmpty
    }()

    /// A GPU-backed Core Image context shared by all renderers.
    static let sharedContext: CIContext = {
        // 8-bit intermediates are plenty for screen content and halve the memory traffic of every frame.
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "Studio", .workingFormat: CIFormat.RGBA8]
        // Virtual machines expose a Metal device that cannot run Core Image's kernels (Metal aborts with "Target
        // device architecture is nil"); render on the CPU there instead.
        guard hasUsableGPU else { return CIContext(options: options.merging([.useSoftwareRenderer: true]) { $1 }) }
        return CIContext(options: options)
    }()

    public init(project: StudioProject, preset: VideoSizePreset = .native, maximumSize: CGSize? = nil) {
        manifest = project.manifest
        edit = project.edit
        layout = StudioLayout(manifest: project.manifest, edit: project.edit, preset: preset, maximumSize: maximumSize)
        cursorTrack = CursorTrack(events: project.events, duration: project.manifest.duration, smoothing: project.edit.cursor.smoothing)
        keptRanges = project.edit.keptRanges(duration: project.manifest.duration)
        clicks = project.events.filter { $0.kind == .click }
        keys = project.events.filter { $0.kind == .key }
        cursorChanges = project.events.filter { $0.kind == .cursor }
        var sprites: [String: (CIImage, CursorSprite)] = [:]
        for sprite in project.manifest.cursors {
            if let image = CIImage(contentsOf: project.cursorImageURL(id: sprite.id)) { sprites[sprite.id] = (image, sprite) }
        }
        self.sprites = sprites
        fallbackCursor = Self.arrowSprite()
        context = Self.sharedContext
        // The background and the screen's shadow never change during a movie: render them once into a bitmap so
        // every frame only composites (the shadow's large blur is the most expensive part of a frame).
        var still = Self.backgroundImage(project.edit.frame, size: layout.canvasSize)
        let screenRect = CGRect(
            x: layout.screenRect.minX, y: layout.canvasSize.height - layout.screenRect.maxY, width: layout.screenRect.width,
            height: layout.screenRect.height)
        if layout.screenShadowRadius > 0, project.edit.frame.shadowOpacity > 0 {
            still = Self.shadow(
                for: screenRect, radius: layout.screenCornerRadius, blur: layout.screenShadowRadius, opacity: project.edit.frame.shadowOpacity
            ).composited(over: still)
        }
        let bounds = CGRect(origin: .zero, size: layout.canvasSize)
        if let rendered = context.createCGImage(still.cropped(to: bounds), from: bounds, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
            background = CIImage(cgImage: rendered)
        } else {
            background = still
        }
        screenMask = layout.screenCornerRadius > 0.5 ? Self.roundedRect(screenRect, radius: layout.screenCornerRadius, color: .white) : nil
    }

    /// Duration of the edited movie.
    public var editedDuration: Double {
        keptRanges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    /// The recording time shown at `time` of the edited movie.
    public func sourceTime(forEditedTime time: Double) -> Double {
        var remaining = max(0, time)
        for range in keptRanges {
            let length = range.upperBound - range.lowerBound
            if remaining <= length { return range.lowerBound + remaining }
            remaining -= length
        }
        return keptRanges.last?.upperBound ?? 0
    }

    /// The edited-movie time at which recording time `source` plays, or nil when it was cut.
    public func editedTime(forSourceTime source: Double) -> Double? {
        var offset = 0.0
        for range in keptRanges {
            if range.contains(source) { return offset + source - range.lowerBound }
            offset += range.upperBound - range.lowerBound
        }
        return nil
    }

    // MARK: - Frame description

    /// The visible part of the screen (normalized, top-left origin) and magnification at a recording time.
    public func viewport(at time: Double) -> (rect: CGRect, scale: CGFloat) {
        let (scale, segment) = ZoomPlanner.scale(at: time, segments: edit.zoomSegments)
        guard scale > 1.001 else { return (CGRect(x: 0, y: 0, width: 1, height: 1), 1) }
        let focus = segment?.focus ?? cursorTrack.focusPosition(at: time)
        return (ZoomPlanner.viewport(scale: scale, focus: focus), scale)
    }

    // MARK: - Rendering

    /// Renders the frame at recording time `time` into `output` (BGRA).
    public func render(screen: CVPixelBuffer?, camera: CVPixelBuffer?, at time: Double, into output: CVPixelBuffer) {
        _ = try? startRendering(screen: screen, camera: camera, at: time, into: output)?.waitUntilCompleted()
    }

    /// Queues the frame on the GPU and returns at once; wait on the task before using `output`. Several frames can
    /// be in flight, which keeps the GPU busy during exports.
    func startRendering(screen: CVPixelBuffer?, camera: CVPixelBuffer?, at time: Double, into output: CVPixelBuffer) -> CIRenderTask? {
        let image = composite(screen: screen.map { CIImage(cvPixelBuffer: $0) }, camera: camera.map { CIImage(cvPixelBuffer: $0) }, at: time)
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        return try? context.startTask(toRender: image, from: CGRect(origin: .zero, size: layout.canvasSize), to: destination, at: .zero)
    }

    /// Renders the frame at `time` as a CGImage (thumbnails and tests).
    public func image(screen: CIImage?, camera: CIImage?, at time: Double) -> CGImage? {
        let image = composite(screen: screen, camera: camera, at: time)
        return context.createCGImage(
            image, from: CGRect(origin: .zero, size: layout.canvasSize), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Core Image uses a bottom-left origin; layout rectangles use top-left.
    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: layout.canvasSize.height - rect.maxY, width: rect.width, height: rect.height)
    }

    func composite(screen: CIImage?, camera: CIImage?, at time: Double) -> CIImage {
        var result = background
        let screenRect = flipped(layout.screenRect)
        let (viewport, zoom) = viewport(at: time)

        if let screen {
            let extent = screen.extent
            // Viewport in source pixels (Core Image origin bottom-left).
            let crop = CGRect(
                x: extent.minX + viewport.minX * extent.width, y: extent.minY + (1 - viewport.maxY) * extent.height,
                width: viewport.width * extent.width, height: viewport.height * extent.height)
            let scaled = screen.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .transformed(by: CGAffineTransform(scaleX: screenRect.width / crop.width, y: screenRect.height / crop.height))
                .transformed(by: CGAffineTransform(translationX: screenRect.minX, y: screenRect.minY))
                .cropped(to: screenRect)
            if let screenMask {
                let filter = CIFilter.blendWithAlphaMask()
                filter.inputImage = scaled
                filter.backgroundImage = result
                filter.maskImage = screenMask
                result = filter.outputImage ?? scaled.composited(over: result)
            } else {
                result = scaled.composited(over: result)
            }
        }

        result = overlays(at: time, viewport: viewport, zoom: zoom, screenRect: screenRect).composited(over: result)

        if let cameraRect = layout.cameraRect, let camera {
            result = cameraBubble(camera, in: flipped(cameraRect)).composited(over: result)
        }
        return result.cropped(to: CGRect(origin: .zero, size: layout.canvasSize))
    }

    /// Converts a normalized screen point to canvas coordinates (bottom-left origin) through the zoom viewport.
    private func canvasPoint(_ point: CGPoint, viewport: CGRect, screenRect: CGRect) -> CGPoint {
        let x = (point.x - viewport.minX) / viewport.width
        let y = (point.y - viewport.minY) / viewport.height
        return CGPoint(x: screenRect.minX + x * screenRect.width, y: screenRect.maxY - y * screenRect.height)
    }

    private func overlays(at time: Double, viewport: CGRect, zoom: CGFloat, screenRect: CGRect) -> CIImage {
        var result = CIImage.empty()
        // Output pixels per point of the recorded content.
        let pixelsPerPoint = layout.screenScale / CGFloat(max(0.0001, manifest.pointsPerPixel)) * zoom
        let cursor = edit.cursor

        if cursor.clickRipples {
            for click in clicks where time >= click.t && time - click.t < 0.5 {
                guard let point = click.point else { continue }
                let progress = (time - click.t) / 0.5
                let eased = 1 - pow(1 - progress, 3)
                let radius = (10 + 26 * eased) * pixelsPerPoint
                let center = canvasPoint(point, viewport: viewport, screenRect: screenRect)
                result = Self.ring(center: center, radius: radius, width: max(2, 3 * pixelsPerPoint), alpha: CGFloat(1 - progress))
                    .composited(over: result)
            }
        }

        if cursor.isVisible {
            let idle = cursorTrack.idleTime(at: time)
            let alpha: CGFloat = cursor.hidesWhenIdle && idle > 2 ? CGFloat(max(0, 1 - (idle - 2) / 0.35)) : 1
            if alpha > 0.01 {
                let position = canvasPoint(cursorTrack.position(at: time), viewport: viewport, screenRect: screenRect)
                if cursor.highlight {
                    result = Self.halo(center: position, radius: 22 * pixelsPerPoint, alpha: 0.38 * alpha).composited(over: result)
                }
                if let (image, sprite) = sprite(at: time) {
                    let scale = pixelsPerPoint * cursor.scale
                    let spriteScale = scale * CGFloat(sprite.width) / max(1, image.extent.width)
                    let height = CGFloat(sprite.height) * scale
                    let origin = CGPoint(x: position.x - CGFloat(sprite.hotSpotX) * scale, y: position.y - height + CGFloat(sprite.hotSpotY) * scale)
                    var drawn = image.transformed(by: CGAffineTransform(scaleX: spriteScale, y: spriteScale))
                        .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
                    if alpha < 1 { drawn = drawn.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)]) }
                    result = drawn.composited(over: result)
                }
            }
        }

        if edit.showsKeystrokes {
            let visible = keys.filter { time >= $0.t && time - $0.t < 1.6 }.suffix(3)
            var x = layout.canvasSize.width / 2
            let badges: [(CIImage, CGFloat)] = visible.compactMap { key in
                guard let label = key.label else { return nil }
                let age = time - key.t
                let alpha = age > 1.25 ? CGFloat(max(0, 1 - (age - 1.25) / 0.35)) : 1
                return (badge(label), alpha)
            }
            let spacing = 10 * layout.screenScale * max(1, CGFloat(manifest.screenWidth) / StudioLayout.referenceWidth)
            let totalWidth = badges.reduce(0) { $0 + $1.0.extent.width } + spacing * CGFloat(max(0, badges.count - 1))
            x -= totalWidth / 2
            let bottom = max(screenRect.minY, 0) + min(screenRect.height, layout.canvasSize.height) * 0.06
            for (image, alpha) in badges {
                var placed = image.transformed(by: CGAffineTransform(translationX: x, y: bottom))
                if alpha < 1 { placed = placed.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)]) }
                result = placed.composited(over: result)
                x += image.extent.width + spacing
            }
        }
        return result
    }

    private func sprite(at time: Double) -> (CIImage, CursorSprite)? {
        let change = cursorChanges.last { $0.t <= time } ?? cursorChanges.first
        if let id = change?.cursor, let sprite = sprites[id] { return sprite }
        return fallbackCursor
    }

    private func cameraBubble(_ camera: CIImage, in rect: CGRect) -> CIImage {
        let style = edit.camera.style
        let extent = camera.extent
        // Fill the square bubble from the centre of the camera picture.
        let side = min(extent.width, extent.height)
        let crop = CGRect(x: extent.midX - side / 2, y: extent.midY - side / 2, width: side, height: side)
        var image = camera.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        if style.mirrored {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -side, y: 0))
        }
        image = image.transformed(by: CGAffineTransform(scaleX: rect.width / side, y: rect.height / side))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        let radius = layout.cameraCornerRadius
        var result = CIImage.empty()
        if style.showsShadow {
            result = Self.shadow(for: rect, radius: radius, blur: rect.width * 0.08, opacity: 0.4).composited(over: result)
        }
        result = Self.masked(image, to: rect, radius: radius).composited(over: result)
        if style.showsBorder {
            result = Self.border(rect: rect, radius: radius, width: max(2, rect.width * 0.018)).composited(over: result)
        }
        return result
    }

    // MARK: - Building blocks

    static func backgroundImage(_ frame: BeautifyStyle, size: CGSize) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        guard frame.isEnabled else { return CIImage(color: .black).cropped(to: bounds) }
        switch frame.background {
        case .transparent:
            return CIImage(color: .clear).cropped(to: bounds)
        case .solid(let color):
            return CIImage(color: CIColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)).cropped(to: bounds)
        case .gradient(let start, let end, let angle):
            let radians = CGFloat(angle) * .pi / 180
            let cosine: CGFloat = cos(radians)
            let sine: CGFloat = sin(radians)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let horizontal: CGFloat = abs(cosine) * size.width
            let vertical: CGFloat = abs(sine) * size.height
            let half: CGFloat = (horizontal + vertical) / 2
            // Angles are measured with y pointing down (90° runs top → bottom); Core Image's y points up.
            let direction = CGPoint(x: cosine, y: -sine)
            let filter = CIFilter.linearGradient()
            filter.point0 = CGPoint(x: center.x - direction.x * half, y: center.y - direction.y * half)
            filter.point1 = CGPoint(x: center.x + direction.x * half, y: center.y + direction.y * half)
            filter.color0 = CIColor(red: start.red, green: start.green, blue: start.blue, alpha: start.alpha)
            filter.color1 = CIColor(red: end.red, green: end.green, blue: end.blue, alpha: end.alpha)
            return (filter.outputImage ?? CIImage(color: .black)).cropped(to: bounds)
        }
    }

    static func roundedRect(_ rect: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
        let filter = CIFilter.roundedRectangleGenerator()
        filter.extent = rect
        filter.radius = Float(max(0, min(radius, min(rect.width, rect.height) / 2)))
        filter.color = color
        return filter.outputImage ?? CIImage.empty()
    }

    static func masked(_ image: CIImage, to rect: CGRect, radius: CGFloat) -> CIImage {
        guard radius > 0.5 else { return image.cropped(to: rect) }
        let mask = roundedRect(rect, radius: radius, color: .white)
        let filter = CIFilter.blendWithAlphaMask()
        filter.inputImage = image
        filter.backgroundImage = CIImage.empty()
        filter.maskImage = mask
        return filter.outputImage?.cropped(to: rect) ?? image.cropped(to: rect)
    }

    static func shadow(for rect: CGRect, radius: CGFloat, blur: CGFloat, opacity: Double) -> CIImage {
        let shape = roundedRect(rect.offsetBy(dx: 0, dy: -blur * 0.35), radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(opacity)))
        let area = rect.insetBy(dx: -blur * 2, dy: -blur * 2)
        // Blur over transparent padding; clamping the shape would smear its edges outward.
        let padded = shape.composited(over: CIImage(color: .clear).cropped(to: area.insetBy(dx: -blur * 2, dy: -blur * 2)))
        return padded.applyingGaussianBlur(sigma: Double(blur) / 2).cropped(to: area)
    }

    static func border(rect: CGRect, radius: CGFloat, width: CGFloat) -> CIImage {
        let outer = roundedRect(rect, radius: radius, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.95))
        let inner = roundedRect(rect.insetBy(dx: width, dy: width), radius: max(0, radius - width), color: .white)
        let filter = CIFilter.sourceOutCompositing()
        filter.inputImage = outer
        filter.backgroundImage = inner
        return filter.outputImage ?? CIImage.empty()
    }

    /// A click ripple: a white ring with a thin dark outline, readable on light and dark content.
    static func ring(center: CGPoint, radius: CGFloat, width: CGFloat, alpha: CGFloat) -> CIImage {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outline = max(1, width * 0.35)
        let dark = border(rect: rect, radius: radius, width: width + outline * 2)
            .applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha * 0.45),
                ])
        let light = border(rect: rect.insetBy(dx: outline, dy: outline), radius: radius - outline, width: width)
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha * 0.95)])
        let fill = roundedRect(rect, radius: radius, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.16 * alpha))
        return light.composited(over: dark).composited(over: fill)
    }

    static func halo(center: CGPoint, radius: CGFloat, alpha: CGFloat) -> CIImage {
        let filter = CIFilter.radialGradient()
        filter.center = center
        filter.radius0 = Float(radius * 0.55)
        filter.radius1 = Float(radius)
        filter.color0 = CIColor(red: 1, green: 0.85, blue: 0.1, alpha: alpha)
        filter.color1 = CIColor(red: 1, green: 0.85, blue: 0.1, alpha: 0)
        return (filter.outputImage ?? CIImage.empty()).cropped(to: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    /// A keystroke badge: white text on a dark rounded pill, sized for the canvas.
    private func badge(_ label: String) -> CIImage {
        let unit = layout.screenScale * max(1, CGFloat(manifest.screenWidth) / StudioLayout.referenceWidth)
        let key = "\(label)|\(Int(unit * 100))"
        if let cached = badgeCache.withLock({ $0[key] }) { return cached }
        let image = Self.drawBadge(label, fontSize: 26 * unit)
        badgeCache.withLock { $0[key] = image }
        return image
    }

    static func drawBadge(_ label: String, fontSize: CGFloat) -> CIImage {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attributed = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetImageBounds(line, nil)
        let typographic = CTLineGetTypographicBounds(line, nil, nil, nil)
        let paddingX = fontSize * 0.7
        let height = (fontSize * 1.9).rounded()
        let width = (CGFloat(typographic) + paddingX * 2).rounded()
        guard
            let context = CGContext(
                data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return CIImage.empty() }
        context.setFillColor(CGColor(gray: 0.08, alpha: 0.82))
        context.addPath(
            CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerWidth: height * 0.28, cornerHeight: height * 0.28, transform: nil))
        context.fillPath()
        context.textPosition = CGPoint(x: paddingX, y: (height - bounds.height) / 2 - bounds.minY)
        CTLineDraw(line, context)
        guard let cgImage = context.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: cgImage)
    }

    /// A macOS-style arrow drawn as vectors, used when a recording has no cursor sprites (or a sprite is missing).
    /// Drawing it ourselves keeps exports identical everywhere, including without a window server session.
    static func arrowSprite() -> (CIImage, CursorSprite)? {
        let scale: CGFloat = 4
        let size = CGSize(width: 16, height: 24)
        guard
            let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Points with a top-left origin; the tip (hot spot) sits at (2, 2).
        let points: [CGPoint] = [
            CGPoint(x: 2, y: 2), CGPoint(x: 2, y: 19), CGPoint(x: 6, y: 15), CGPoint(x: 9, y: 21.5), CGPoint(x: 11.5, y: 20.4),
            CGPoint(x: 8.6, y: 14), CGPoint(x: 14, y: 14),
        ]
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: $0.x * scale, y: (size.height - $0.y) * scale) })
        path.closeSubpath()
        context.setLineJoin(.round)
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.setLineWidth(2.6 * scale)
        context.strokePath()
        context.addPath(path)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath()
        guard let image = context.makeImage() else { return nil }
        return (CIImage(cgImage: image), CursorSprite(id: "arrow", width: size.width, height: size.height, hotSpotX: 2, hotSpotY: 2))
    }
}
