import AnnotationKit
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Metal
import os

/// Draws studio frames: background, device frame, zoomed screen, overlays, pointer, clicks, keystrokes, captions,
/// the camera and title cards.
///
/// The same renderer feeds the editor preview and every export, so what the user sees is what gets exported. It is
/// immutable after creation (a new renderer is made when the edit changes) and safe to use from any thread. Times
/// passed to the render methods are movie times; everything recorded (events, zooms, captions, overlays) is looked up
/// in recording time through `timeline`.
public final class StudioRenderer: @unchecked Sendable {
    public let manifest: StudioManifest
    public let edit: StudioEdit
    public let layout: StudioLayout
    public let cursorTrack: CursorTrack
    public let timeline: EditTimeline

    private let clicks: [RecordingEvent]
    private let keys: [RecordingEvent]
    private let cursorChanges: [RecordingEvent]
    private let sprites: [String: (image: CIImage, sprite: CursorSprite)]
    private let fallbackCursor: (image: CIImage, sprite: CursorSprite)?
    private let background: CIImage
    private let logos: [String: CIImage]
    private let overlayImages: [UUID: CIImage]
    private let context: CIContext
    private let imageCache = OSAllocatedUnfairLock(initialState: [String: CIImage]())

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
        timeline = project.edit.timeline(duration: project.manifest.duration)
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
        background = Self.renderStill(Self.backdrop(for: project, size: layout.canvasSize, unit: layout.unit), size: layout.canvasSize, context: context)
        var logos: [String: CIImage] = [:]
        for name in [project.edit.intro.logo, project.edit.outro.logo].compactMap({ $0 }) {
            if let image = CIImage(contentsOf: project.assetURL(name)) { logos[name] = image }
        }
        self.logos = logos
        overlayImages = Self.loadOverlays(project)
    }

    /// Duration of the edited movie.
    public var editedDuration: Double { timeline.duration }

    /// The recording time shown at movie time `time` (the nearest recording time during title cards).
    public func sourceTime(forEditedTime time: Double) -> Double {
        if let source = timeline.sourceTime(forMovieTime: time) { return source }
        return time < timeline.introDuration ? (timeline.pieces.first?.sourceStart ?? 0) : (timeline.pieces.last?.sourceEnd ?? 0)
    }

    /// The movie time at which recording time `source` plays, or nil when it was trimmed or cut.
    public func editedTime(forSourceTime source: Double) -> Double? {
        timeline.movieTime(forSourceTime: source)
    }

    // MARK: - Frame description

    /// The visible part of the screen (normalized, top-left origin) and magnification at a recording time.
    public func viewport(at time: Double) -> (rect: CGRect, scale: CGFloat) {
        let (scale, segment) = ZoomPlanner.scale(at: time, segments: edit.zoomSegments)
        guard scale > 1.001 else { return (CGRect(x: 0, y: 0, width: 1, height: 1), 1) }
        let focus = segment?.focus ?? cursorTrack.focusPosition(at: time)
        return (ZoomPlanner.viewport(scale: scale, focus: focus), scale)
    }

    /// Seconds camera arrangements take to change.
    static let arrangementTransition: Double = 0.4

    /// Screen and camera placement at a recording time, easing between arrangements.
    public func arrangement(at time: Double) -> ArrangementGeometry {
        let current = edit.cameraArrangement(at: time)
        let target = layout.geometry(for: current)
        // Where the current arrangement began, and what came before it.
        let boundaries = edit.cameraSegments.flatMap { [$0.start, $0.end] }.filter { $0 <= time }.sorted()
        guard let boundary = boundaries.last, time - boundary < Self.arrangementTransition else { return target }
        let previous = edit.cameraArrangement(at: boundary - 0.0001)
        guard previous != current else { return target }
        let progress = CGFloat((time - boundary) / Self.arrangementTransition)
        let eased = progress * progress * (3 - 2 * progress)
        return layout.geometry(for: previous).interpolated(to: target, progress: eased)
    }

    // MARK: - Rendering

    /// Renders the frame at movie time `time` into `output`.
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

    /// Renders the frame at movie time `time` as a CGImage (thumbnails, site images and tests).
    public func image(screen: CIImage?, camera: CIImage?, at time: Double) -> CGImage? {
        let image = composite(screen: screen, camera: camera, at: time)
        return context.createCGImage(
            image, from: CGRect(origin: .zero, size: layout.canvasSize), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Core Image uses a bottom-left origin; layout rectangles use top-left.
    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: layout.canvasSize.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private var canvasBounds: CGRect { CGRect(origin: .zero, size: layout.canvasSize) }

    func composite(screen: CIImage?, camera: CIImage?, at movieTime: Double) -> CIImage {
        switch timeline.position(atMovieTime: movieTime) {
        case .intro(let progress):
            return card(edit.intro, progress: progress, duration: timeline.introDuration).cropped(to: canvasBounds)
        case .outro(let progress):
            return card(edit.outro, progress: progress, duration: timeline.outroDuration).cropped(to: canvasBounds)
        case .content(let source):
            return frame(screen: screen, camera: camera, at: source).cropped(to: canvasBounds)
        }
    }

    /// Playback rate at a recording time (speed segments change how fast things move on screen).
    private func rate(at source: Double) -> CGFloat {
        CGFloat(timeline.piece(containingSourceTime: source)?.rate ?? 1)
    }

    private func frame(screen: CIImage?, camera: CIImage?, at time: Double) -> CIImage {
        var result = background
        let geometry = arrangement(at: time)
        let screenFrame = flipped(geometry.screenFrame)
        let contentRect = flipped(geometry.contentRect)
        let (viewport, zoom) = viewport(at: time)
        let unit = geometry.contentRect.width / max(1, layout.contentRect.width)

        // Without a camera picture (camera off, or its movie ended early) the screen stays visible.
        let screenAlpha = camera == nil || geometry.cameraAlpha < 0.01 ? 1 : geometry.screenAlpha
        if screenAlpha > 0.01 {
            var screenLayer = CIImage.empty()
            if layout.screenShadowRadius > 0, edit.frame.shadowOpacity > 0 {
                screenLayer = shadow(for: screenFrame, unit: unit).composited(over: screenLayer)
            }
            screenLayer = deviceChrome(screenFrame: screenFrame, contentRect: contentRect, unit: unit).composited(over: screenLayer)
            var content = CIImage.empty()
            if let screen {
                content = place(screen, viewport: viewport, in: contentRect)
                content = motionBlurred(content, at: time, viewport: viewport, zoom: zoom, contentRect: contentRect)
            }
            if let overlay = overlayImage(at: time) {
                content = place(overlay.image, viewport: viewport, in: contentRect, alpha: overlay.alpha).composited(over: content)
            }
            content = pointer(at: time, viewport: viewport, zoom: zoom, contentRect: contentRect).composited(over: content)
            screenLayer = maskedScreen(content, screenFrame: screenFrame, contentRect: contentRect, unit: unit).composited(over: screenLayer)
            result = Self.faded(screenLayer, alpha: screenAlpha).composited(over: result)
        }

        if let camera, geometry.cameraAlpha > 0.01, geometry.cameraRect.width > 1 {
            let showsChrome = geometry.cameraRect.width < layout.canvasSize.width * 0.9
            let bubble = cameraImage(camera, in: flipped(geometry.cameraRect), radius: geometry.cameraCornerRadius, chrome: showsChrome)
            result = Self.faded(bubble, alpha: geometry.cameraAlpha).composited(over: result)
        }

        let captionHeight = captionLayer(at: time).map { layer -> CGFloat in
            result = layer.image.composited(over: result)
            return layer.bottomInset
        }
        result = keystrokes(at: time, bottomInset: captionHeight ?? 0).composited(over: result)
        return result
    }

    // MARK: - Screen

    /// Scales the visible part of `image` (the zoom viewport) into `rect` (Core Image coordinates).
    private func place(_ image: CIImage, viewport: CGRect, in rect: CGRect, alpha: CGFloat = 1) -> CIImage {
        let extent = image.extent
        let crop = CGRect(
            x: extent.minX + viewport.minX * extent.width, y: extent.minY + (1 - viewport.maxY) * extent.height,
            width: viewport.width * extent.width, height: viewport.height * extent.height)
        let placed = image.cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: rect.width / crop.width, y: rect.height / crop.height))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            .cropped(to: rect)
        return Self.faded(placed, alpha: alpha)
    }

    /// Blurs the screen along the camera's movement while zooming or panning.
    private func motionBlurred(_ image: CIImage, at time: Double, viewport: CGRect, zoom: CGFloat, contentRect: CGRect) -> CIImage {
        guard edit.motionBlur, edit.motionBlurAmount > 0 else { return image }
        let dt = 1.0 / 120
        let before = self.viewport(at: time - dt)
        let after = self.viewport(at: time + dt)
        let speed = rate(at: time)
        // Exposure: a fraction of a 60 fps frame, scaled by the user's amount.
        let exposure = CGFloat(1.0 / 60) * edit.motionBlurAmount * 1.6 * speed
        let dx = (after.rect.midX - before.rect.midX) / CGFloat(2 * dt) / viewport.width * contentRect.width
        let dy = (after.rect.midY - before.rect.midY) / CGFloat(2 * dt) / viewport.height * contentRect.height
        var result = image
        let panLength = hypot(dx, dy) * exposure
        if panLength > 1.5 {
            let filter = CIFilter.motionBlur()
            filter.inputImage = image.clampedToExtent()
            filter.radius = Float(min(60, panLength))
            // Content moves opposite to the viewport; y flips into Core Image coordinates.
            filter.angle = Float(atan2(dy, -dx))
            result = (filter.outputImage ?? image).cropped(to: image.extent)
        }
        let zoomRate = abs(log(after.scale / max(0.001, before.scale))) / CGFloat(2 * dt)
        let zoomLength = zoomRate * exposure * contentRect.width * 0.5
        if zoomLength > 1.5 {
            let filter = CIFilter.zoomBlur()
            filter.inputImage = result.clampedToExtent()
            filter.center = CGPoint(x: contentRect.midX, y: contentRect.midY)
            filter.amount = Float(min(30, zoomLength))
            result = (filter.outputImage ?? result).cropped(to: image.extent)
        }
        return result
    }

    /// The screen's shadow. Each camera arrangement's resting frame gets one pre-rendered shadow; during a layout
    /// change the closest one is moved and scaled, so transitions never render a new canvas-sized bitmap per frame.
    private func shadow(for frame: CGRect, unit: CGFloat) -> CIImage {
        let resting = CameraArrangement.allCases.map { arrangement -> (frame: CGRect, unit: CGFloat) in
            let geometry = layout.geometry(for: arrangement)
            return (flipped(geometry.screenFrame), geometry.contentRect.width / max(1, layout.contentRect.width))
        }
        func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
            abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
        }
        guard let base = resting.min(by: { distance($0.frame, frame) < distance($1.frame, frame) }) else { return .empty() }
        let image = restingShadow(for: base.frame, unit: base.unit)
        guard distance(base.frame, frame) > 0.5 else { return image }
        let sx = frame.width / max(1, base.frame.width)
        let sy = frame.height / max(1, base.frame.height)
        return image.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: frame.minX - base.frame.minX * sx, ty: frame.minY - base.frame.minY * sy))
    }

    private func restingShadow(for frame: CGRect, unit: CGFloat) -> CIImage {
        let key = "shadow-\(Int(frame.minX))-\(Int(frame.minY))-\(Int(frame.width))-\(Int(frame.height))"
        return cached(key) {
            // A transparent window keeps its own rounded corners; its shadow follows a macOS window's radius.
            let radius = manifest.hasAlpha && layout.deviceFrame == .none ? windowCornerRadius(unit: unit) : layout.screenCornerRadius * unit
            let shape = Self.shadow(for: frame, radius: radius, blur: layout.screenShadowRadius * unit, opacity: edit.frame.shadowOpacity)
            return Self.renderStill(shape, size: layout.canvasSize, context: context)
        }
    }

    /// Corner radius of a macOS window in output pixels.
    private func windowCornerRadius(unit: CGFloat) -> CGFloat {
        let pixelsPerPoint = layout.contentRect.width / max(1, CGFloat(manifest.screenWidth)) / CGFloat(max(0.0001, manifest.pointsPerPixel))
        return 12 * pixelsPerPoint * unit
    }

    /// The device frame's chrome around (laptop) or above (browser toolbar) the screen.
    private func deviceChrome(screenFrame: CGRect, contentRect: CGRect, unit: CGFloat) -> CIImage {
        switch layout.deviceFrame {
        case .none:
            return .empty()
        case .browser:
            let toolbar = CGRect(x: screenFrame.minX, y: contentRect.maxY, width: screenFrame.width, height: screenFrame.maxY - contentRect.maxY)
            // The toolbar carries the frame's top corners, so the whole browser window shares one radius.
            let radius = min(layout.screenCornerRadius * unit, toolbar.height)
            let key = "browser-\(Int(toolbar.width))x\(Int(toolbar.height))-\(Int(radius))-\(edit.browserAddress)"
            let image = cached(key) { Self.drawBrowserToolbar(size: toolbar.size, address: edit.browserAddress, radius: radius) }
            return image.transformed(by: CGAffineTransform(translationX: toolbar.minX, y: toolbar.minY))
        case .laptop:
            let bezel = screenFrame.width * 0.022
            let key = "laptop-\(Int(screenFrame.width))x\(Int(screenFrame.height))"
            let image = cached(key) { Self.drawLaptop(screenSize: screenFrame.size, bezel: bezel, radius: layout.screenCornerRadius * unit) }
            return image.transformed(
                by: CGAffineTransform(
                    translationX: screenFrame.minX - image.extent.width / 2 + screenFrame.width / 2, y: screenFrame.minY - screenFrame.width * 0.045))
        }
    }

    /// Clips the screen to its rounded frame (a window recorded with transparency keeps its own shape).
    private func maskedScreen(_ content: CIImage, screenFrame: CGRect, contentRect: CGRect, unit: CGFloat) -> CIImage {
        let radius = layout.screenCornerRadius * unit
        if manifest.hasAlpha, layout.deviceFrame == .none { return content.cropped(to: contentRect) }
        // Inside a device frame a transparent window's own rounded corners would leave gaps; fill them with the
        // window's edge.
        let content = manifest.hasAlpha ? Self.fillingWindowCorners(content, in: contentRect, radius: windowCornerRadius(unit: unit)) : content
        switch layout.deviceFrame {
        case .browser:
            // The toolbar carries the top corners; only the bottom corners of the page are rounded.
            let mask = Self.roundedRect(contentRect.insetBy(dx: 0, dy: -radius).offsetBy(dx: 0, dy: radius), radius: radius, color: .white)
                .cropped(to: contentRect)
            return Self.blend(content, mask: mask, in: contentRect)
        case .laptop:
            return content.cropped(to: contentRect)
        case .none:
            guard radius > 0.5 else { return content.cropped(to: contentRect) }
            return Self.blend(content, mask: Self.roundedRect(contentRect, radius: radius, color: .white), in: contentRect)
        }
    }

    // MARK: - Overlays

    private func overlayImage(at time: Double) -> (image: CIImage, alpha: CGFloat)? {
        guard let overlay = edit.overlays.last(where: { time >= $0.start && time < $0.end }), let image = overlayImages[overlay.id] else { return nil }
        let fade = 0.2
        let alpha = min(1, (time - overlay.start) / fade, (overlay.end - time) / fade)
        return (image, CGFloat(max(0, alpha)))
    }

    /// Loads each overlay's picture, drawn when it was saved (see `OverlayRendering`).
    static func loadOverlays(_ project: StudioProject) -> [UUID: CIImage] {
        var images: [UUID: CIImage] = [:]
        for overlay in project.edit.overlays {
            if let image = CIImage(contentsOf: project.overlayImageURL(overlay.id)) { images[overlay.id] = image }
        }
        return images
    }

    // MARK: - Pointer

    /// Converts a normalized screen point to canvas coordinates (bottom-left origin) through the zoom viewport.
    private func canvasPoint(_ point: CGPoint, viewport: CGRect, contentRect: CGRect) -> CGPoint {
        let x = (point.x - viewport.minX) / viewport.width
        let y = (point.y - viewport.minY) / viewport.height
        return CGPoint(x: contentRect.minX + x * contentRect.width, y: contentRect.maxY - y * contentRect.height)
    }

    private func pointer(at time: Double, viewport: CGRect, zoom: CGFloat, contentRect: CGRect) -> CIImage {
        var result = CIImage.empty()
        // Output pixels per point of the recorded content.
        let screenScale = contentRect.width / max(1, CGFloat(manifest.screenWidth))
        let pixelsPerPoint = screenScale / CGFloat(max(0.0001, manifest.pointsPerPixel)) * zoom
        let cursor = edit.cursor

        if cursor.clickRipples, cursor.rippleStyle != .none {
            for click in clicks where time >= click.t && time - click.t < 0.5 {
                guard let point = click.point else { continue }
                let progress = (time - click.t) / 0.5
                let eased = 1 - pow(1 - progress, 3)
                let center = canvasPoint(point, viewport: viewport, contentRect: contentRect)
                switch cursor.rippleStyle {
                case .ring:
                    let radius = (10 + 26 * eased) * pixelsPerPoint
                    result = Self.ring(
                        center: center, radius: radius, width: max(2, 3 * pixelsPerPoint), alpha: CGFloat(1 - progress), color: cursor.rippleColor
                    )
                    .composited(over: result)
                case .pulse:
                    let radius = (8 + 24 * eased) * pixelsPerPoint
                    let color = cursor.rippleColor
                    result = Self.roundedRect(
                        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), radius: radius,
                        color: CIColor(red: color.red, green: color.green, blue: color.blue, alpha: CGFloat(0.45 * (1 - progress)))
                    ).composited(over: result)
                case .none:
                    break
                }
            }
        }

        guard cursor.isVisible else { return result }
        let idle = cursorTrack.idleTime(at: time)
        let alpha: CGFloat = cursor.hidesWhenIdle && idle > 2 ? CGFloat(max(0, 1 - (idle - 2) / 0.35)) : 1
        guard alpha > 0.01 else { return result }
        let position = canvasPoint(cursorTrack.position(at: time), viewport: viewport, contentRect: contentRect)
        if cursor.highlight {
            result = Self.halo(center: position, radius: 22 * pixelsPerPoint, alpha: 0.38 * alpha).composited(over: result)
        }
        guard let (image, sprite) = sprite(at: time) else { return result }
        let squash = cursor.clickAnimation ? clickSquash(at: time) : 1
        let scale = pixelsPerPoint * cursor.scale * squash
        let spriteScale = scale * CGFloat(sprite.width) / max(1, image.extent.width)
        let height = CGFloat(sprite.height) * scale
        let origin = CGPoint(x: position.x - CGFloat(sprite.hotSpotX) * scale, y: position.y - height + CGFloat(sprite.hotSpotY) * scale)
        var drawn = image.transformed(by: CGAffineTransform(scaleX: spriteScale, y: spriteScale))
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
        if edit.motionBlur, edit.motionBlurAmount > 0 {
            let dt = 1.0 / 120
            let a = canvasPoint(cursorTrack.position(at: time - dt), viewport: viewport, contentRect: contentRect)
            let b = canvasPoint(cursorTrack.position(at: time + dt), viewport: viewport, contentRect: contentRect)
            let length = hypot(b.x - a.x, b.y - a.y) / CGFloat(2 * dt) * CGFloat(1.0 / 60) * edit.motionBlurAmount * 1.6 * rate(at: time)
            if length > 1.5 {
                let filter = CIFilter.motionBlur()
                filter.inputImage = drawn
                filter.radius = Float(min(40, length))
                filter.angle = Float(atan2(b.y - a.y, b.x - a.x))
                let extent = drawn.extent.insetBy(dx: -length * 2, dy: -length * 2)
                drawn = (filter.outputImage ?? drawn).cropped(to: extent)
            }
        }
        return Self.faded(drawn, alpha: alpha).composited(over: result)
    }

    /// Pointer size multiplier: a quick squash and spring back after each click.
    func clickSquash(at time: Double) -> CGFloat {
        guard let click = clicks.last(where: { $0.t <= time }), time - click.t < 0.25 else { return 1 }
        let progress = (time - click.t) / 0.25
        return 1 - 0.18 * CGFloat(sin(progress * .pi))
    }

    private func sprite(at time: Double) -> (CIImage, CursorSprite)? {
        let change = cursorChanges.last { $0.t <= time } ?? cursorChanges.first
        if let id = change?.cursor, let sprite = sprites[id] { return sprite }
        return fallbackCursor
    }

    // MARK: - Keystrokes and captions

    private func keystrokes(at time: Double, bottomInset: CGFloat) -> CIImage {
        guard edit.showsKeystrokes else { return .empty() }
        var result = CIImage.empty()
        let visible = keys.filter { time >= $0.t && time - $0.t < 1.6 }.suffix(3)
        let badges: [(CIImage, CGFloat)] = visible.compactMap { key in
            guard let label = key.label else { return nil }
            let age = time - key.t
            let alpha = age > 1.25 ? CGFloat(max(0, 1 - (age - 1.25) / 0.35)) : 1
            return (badge(label), alpha)
        }
        guard !badges.isEmpty else { return result }
        let spacing = 10 * layout.unit
        let totalWidth = badges.reduce(0) { $0 + $1.0.extent.width } + spacing * CGFloat(badges.count - 1)
        var x = layout.canvasSize.width / 2 - totalWidth / 2
        let bottom = max(bottomInset, layout.canvasSize.height * 0.05)
        for (image, alpha) in badges {
            result = Self.faded(image.transformed(by: CGAffineTransform(translationX: x, y: bottom)), alpha: alpha).composited(over: result)
            x += image.extent.width + spacing
        }
        return result
    }

    /// The caption at `time`, with how much room it takes at the bottom (so keystrokes can sit above it).
    private func captionLayer(at time: Double) -> (image: CIImage, bottomInset: CGFloat)? {
        let style = edit.captionStyle
        guard style.isVisible, let caption = edit.captions.first(where: { time >= $0.start && time < $0.end }) else { return nil }
        let spoken = caption.words.filter { $0.start <= time }.count
        let highlight = style.look == .karaoke && !caption.words.isEmpty ? spoken : -1
        let fontSize = (layout.canvasSize.height * style.size.fraction).rounded()
        let maxWidth = layout.canvasSize.width * 0.8
        let key = "caption-\(caption.id)-\(caption.text.hashValue)-\(style.look.rawValue)-\(Int(fontSize))-\(highlight)"
        let image = cached(key) { Self.drawCaption(caption, look: style.look, fontSize: fontSize, maxWidth: maxWidth, highlightedWords: highlight) }
        let margin = layout.canvasSize.height * 0.05
        let x = (layout.canvasSize.width - image.extent.width) / 2
        let y = style.position == .bottom ? margin : layout.canvasSize.height - margin - image.extent.height
        let placed = image.transformed(by: CGAffineTransform(translationX: x, y: y))
        let fade = 0.12
        let alpha = CGFloat(max(0, min(1, (time - caption.start) / fade, (caption.end - time) / fade)))
        return (Self.faded(placed, alpha: alpha), style.position == .bottom ? y + image.extent.height + 10 * layout.unit : 0)
    }

    // MARK: - Camera

    private func cameraImage(_ camera: CIImage, in rect: CGRect, radius: CGFloat, chrome: Bool) -> CIImage {
        let style = edit.camera.style
        let extent = camera.extent
        // Fill the target shape from the centre of the camera picture.
        let targetAspect = rect.width / max(1, rect.height)
        var crop = extent
        if extent.width / extent.height > targetAspect {
            crop.size.width = extent.height * targetAspect
        } else {
            crop.size.height = extent.width / targetAspect
        }
        crop.origin = CGPoint(x: extent.midX - crop.width / 2, y: extent.midY - crop.height / 2)
        var image = camera.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        if style.mirrored {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -crop.width, y: 0))
        }
        image = image.transformed(by: CGAffineTransform(scaleX: rect.width / crop.width, y: rect.height / crop.height))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        var result = CIImage.empty()
        if chrome, style.showsShadow {
            result = Self.shadow(for: rect, radius: radius, blur: min(rect.width, rect.height) * 0.08, opacity: 0.4).composited(over: result)
        }
        result = Self.masked(image, to: rect, radius: radius).composited(over: result)
        if chrome, style.showsBorder {
            result = Self.border(rect: rect, radius: radius, width: max(2, min(rect.width, rect.height) * 0.018)).composited(over: result)
        }
        return result
    }

    // MARK: - Title cards

    private func card(_ card: TitleCard, progress: Double, duration: Double) -> CIImage {
        var result = background
        let elapsed = progress * duration
        let fade = min(0.4, duration / 4)
        let alpha = CGFloat(max(0, min(1, elapsed / fade, (duration - elapsed) / fade)))
        let key = "card-\(card.title.hashValue)-\(card.subtitle.hashValue)-\(card.logo ?? "")"
        let content = cached(key) {
            Self.drawCard(card, logo: card.logo.flatMap { logos[$0] }, size: layout.canvasSize, context: context)
        }
        // The text rises slightly while it fades in.
        let rise = (1 - alpha) * layout.canvasSize.height * 0.015
        result = Self.faded(content.transformed(by: CGAffineTransform(translationX: 0, y: -rise)), alpha: alpha).composited(over: result)
        return result
    }

    // MARK: - Caching

    private func cached(_ key: String, make: () -> CIImage) -> CIImage {
        if let image = imageCache.withLock({ $0[key] }) { return image }
        let image = make()
        imageCache.withLock { cache in
            if cache.count > 160 { cache.removeAll() }
            cache[key] = image
        }
        return image
    }

    /// A keystroke badge: white text on a dark rounded pill, sized for the canvas.
    private func badge(_ label: String) -> CIImage {
        cached("badge-\(label)-\(Int(layout.unit * 100))") { Self.drawBadge(label, fontSize: 26 * layout.unit) }
    }

    // MARK: - Building blocks

    static func backgroundImage(_ frame: BeautifyStyle, size: CGSize) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        guard frame.isEnabled else { return CIImage(color: .black).cropped(to: bounds) }
        switch frame.background {
        case .transparent:
            return CIImage(color: .clear).cropped(to: bounds)
        case .wallpaper(let id):
            guard let image = Wallpaper.named(id)?.image(size: size) else { return CIImage(color: .black).cropped(to: bounds) }
            return CIImage(cgImage: image).cropped(to: bounds)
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
    static func ring(center: CGPoint, radius: CGFloat, width: CGFloat, alpha: CGFloat, color: RGBAColor = .white) -> CIImage {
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
            .applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: CGFloat(color.red), y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: CGFloat(color.green), z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(color.blue), w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha * 0.95),
                ])
        let fill = roundedRect(
            rect, radius: radius, color: CIColor(red: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: 0.16 * alpha))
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

    // MARK: - Stills and chrome

    /// The movie's backdrop: the user's image (optionally blurred), the saved desktop picture, or the frame background.
    static func backdrop(for project: StudioProject, size: CGSize, unit: CGFloat) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        let edit = project.edit
        guard edit.frame.isEnabled, let name = edit.backgroundImage else { return backgroundImage(edit.frame, size: size) }
        let url = name == "desktop.jpg" ? project.desktopBackgroundURL : project.assetURL(name)
        guard let image = CIImage(contentsOf: url) else { return backgroundImage(edit.frame, size: size) }
        // Aspect fill, centred.
        let extent = image.extent
        let factor = max(size.width / extent.width, size.height / extent.height)
        var filled = image.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        filled = filled.transformed(
            by: CGAffineTransform(
                translationX: (size.width - extent.width * factor) / 2 - filled.extent.minX, y: (size.height - extent.height * factor) / 2 - filled.extent.minY)
        )
        if edit.backgroundBlur > 0 {
            filled = filled.clampedToExtent().applyingGaussianBlur(sigma: Double(edit.backgroundBlur * unit))
        }
        return filled.cropped(to: bounds)
    }

    /// Renders an image once into a bitmap so later frames only composite it.
    static func renderStill(_ image: CIImage, size: CGSize, context: CIContext) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        guard let rendered = context.createCGImage(image.cropped(to: bounds), from: bounds, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else { return image }
        return CIImage(cgImage: rendered)
    }

    static func faded(_ image: CIImage, alpha: CGFloat) -> CIImage {
        guard alpha < 0.999 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, alpha))])
    }

    static func blend(_ image: CIImage, mask: CIImage, in rect: CGRect) -> CIImage {
        let filter = CIFilter.blendWithAlphaMask()
        filter.inputImage = image
        filter.backgroundImage = CIImage.empty()
        filter.maskImage = mask
        return filter.outputImage?.cropped(to: rect) ?? image.cropped(to: rect)
    }

    private static func bitmap(_ size: CGSize, draw: (CGContext) -> Void) -> CIImage {
        let width = max(1, Int(size.width.rounded(.up)))
        let height = max(1, Int(size.height.rounded(.up)))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .empty() }
        draw(context)
        guard let image = context.makeImage() else { return .empty() }
        return CIImage(cgImage: image)
    }

    /// Lays a transparent window over a slightly larger copy of itself, so the empty corners outside its rounded shape
    /// take the colour of the window's edge.
    static func fillingWindowCorners(_ content: CIImage, in rect: CGRect, radius: CGFloat) -> CIImage {
        guard radius > 0.5, rect.width > radius * 4, rect.height > radius * 4 else { return content }
        let grown = rect.insetBy(dx: -radius, dy: -radius)
        let transform = CGAffineTransform(translationX: grown.minX, y: grown.minY)
            .scaledBy(x: grown.width / rect.width, y: grown.height / rect.height)
            .translatedBy(x: -rect.minX, y: -rect.minY)
        return content.composited(over: content.transformed(by: transform)).cropped(to: rect)
    }

    /// A browser toolbar: window buttons and a rounded address field. Its top corners use the frame's `radius`; the
    /// page below rounds the bottom ones.
    static func drawBrowserToolbar(size: CGSize, address: String, radius: CGFloat) -> CIImage {
        bitmap(size) { context in
            context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1))
            let corner = max(0, min(radius, size.height, size.width / 2))
            // Extending the shape below the bitmap keeps the bottom edge square.
            let shape = CGRect(x: 0, y: -corner, width: size.width, height: size.height + corner)
            context.addPath(CGPath(roundedRect: shape, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.fillPath()
            context.setFillColor(CGColor(gray: 0.82, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: max(1, size.height * 0.02)))
            let dot = size.height * 0.24
            let colors: [CGColor] = [
                CGColor(red: 1, green: 0.37, blue: 0.34, alpha: 1), CGColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                CGColor(red: 0.16, green: 0.79, blue: 0.25, alpha: 1),
            ]
            for (index, color) in colors.enumerated() {
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: size.height * 0.42 + CGFloat(index) * dot * 1.6, y: (size.height - dot) / 2, width: dot, height: dot))
            }
            let field = CGRect(x: size.width * 0.25, y: size.height * 0.2, width: size.width * 0.5, height: size.height * 0.6)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(CGPath(roundedRect: field, cornerWidth: field.height / 2, cornerHeight: field.height / 2, transform: nil))
            context.fillPath()
            let font = NSFont.systemFont(ofSize: field.height * 0.5, weight: .regular)
            let text = NSAttributedString(string: address, attributes: [.font: font, .foregroundColor: NSColor(white: 0.25, alpha: 1)])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetImageBounds(line, nil)
            context.textPosition = CGPoint(x: field.midX - bounds.width / 2 - bounds.minX, y: field.midY - bounds.height / 2 - bounds.minY)
            CTLineDraw(line, context)
        }
    }

    /// A generic laptop: a dark bezel around the screen and a light base below it.
    static func drawLaptop(screenSize: CGSize, bezel: CGFloat, radius: CGFloat) -> CIImage {
        let baseHeight = screenSize.width * 0.032
        let baseWidth = screenSize.width * 1.16
        let lidSize = CGSize(width: screenSize.width + bezel * 2, height: screenSize.height + bezel * 2)
        let size = CGSize(width: baseWidth, height: lidSize.height + baseHeight)
        return bitmap(size) { context in
            let lid = CGRect(x: (size.width - lidSize.width) / 2, y: baseHeight, width: lidSize.width, height: lidSize.height)
            context.setFillColor(CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            context.addPath(CGPath(roundedRect: lid, cornerWidth: radius + bezel, cornerHeight: radius + bezel, transform: nil))
            context.fillPath()
            let base = CGRect(x: 0, y: 0, width: baseWidth, height: baseHeight)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: base.minX + baseHeight * 0.6, y: base.minY))
            path.addLine(to: CGPoint(x: base.maxX - baseHeight * 0.6, y: base.minY))
            path.addQuadCurve(to: CGPoint(x: base.maxX, y: base.maxY), control: CGPoint(x: base.maxX, y: base.minY))
            path.addLine(to: CGPoint(x: base.minX, y: base.maxY))
            path.addQuadCurve(to: CGPoint(x: base.minX + baseHeight * 0.6, y: base.minY), control: CGPoint(x: base.minX, y: base.minY))
            path.closeSubpath()
            context.addPath(path)
            context.setFillColor(CGColor(red: 0.78, green: 0.78, blue: 0.8, alpha: 1))
            context.fillPath()
            let notch = CGRect(x: size.width / 2 - baseWidth * 0.07, y: baseHeight * 0.55, width: baseWidth * 0.14, height: baseHeight * 0.45)
            context.setFillColor(CGColor(red: 0.62, green: 0.62, blue: 0.65, alpha: 1))
            context.addPath(CGPath(roundedRect: notch, cornerWidth: notch.height / 2, cornerHeight: notch.height / 2, transform: nil))
            context.fillPath()
        }
    }

    /// A caption: up to two lines of white text on a dark bar or pill; with karaoke, spoken words are highlighted.
    static func drawCaption(_ caption: Caption, look: CaptionStyle.Look, fontSize: CGFloat, maxWidth: CGFloat, highlightedWords: Int) -> CIImage {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString()
        if look == .karaoke, !caption.words.isEmpty {
            for (index, word) in caption.words.enumerated() {
                let color = index < highlightedWords ? NSColor(red: 1, green: 0.83, blue: 0.2, alpha: 1) : NSColor.white
                text.append(NSAttributedString(string: (index > 0 ? " " : "") + word.text, attributes: [.font: font, .foregroundColor: color]))
            }
        } else {
            text.append(NSAttributedString(string: caption.text, attributes: [.font: font, .foregroundColor: NSColor.white]))
        }
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let textSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil, CGSize(width: maxWidth - fontSize * 1.6, height: fontSize * 3), nil)
        let padding = CGSize(width: fontSize * 0.8, height: fontSize * 0.4)
        let size = CGSize(width: ceil(textSize.width) + padding.width * 2, height: ceil(textSize.height) + padding.height * 2)
        return bitmap(size) { context in
            let rect = CGRect(origin: .zero, size: size)
            context.setFillColor(CGColor(gray: 0.05, alpha: look == .bar ? 0.72 : 0.8))
            let corner = look == .bar ? fontSize * 0.15 : min(size.height / 2, fontSize * 0.7)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.fillPath()
            let path = CGPath(rect: CGRect(x: padding.width, y: padding.height, width: ceil(textSize.width), height: ceil(textSize.height)), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            CTFrameDraw(frame, context)
        }
    }

    /// A title card's content (logo, title and subtitle) on a transparent canvas.
    static func drawCard(_ card: TitleCard, logo: CIImage?, size: CGSize, context: CIContext) -> CIImage {
        let logoImage: CGImage? = logo.flatMap { context.createCGImage($0, from: $0.extent) }
        return bitmap(size) { ctx in
            let titleFont = NSFont.systemFont(ofSize: size.height * 0.075, weight: .bold)
            let subtitleFont = NSFont.systemFont(ofSize: size.height * 0.038, weight: .medium)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
            shadow.shadowBlurRadius = size.height * 0.01
            shadow.shadowOffset = CGSize(width: 0, height: -size.height * 0.003)
            let title = NSAttributedString(string: card.title, attributes: [.font: titleFont, .foregroundColor: NSColor.white, .shadow: shadow])
            let subtitle = NSAttributedString(
                string: card.subtitle, attributes: [.font: subtitleFont, .foregroundColor: NSColor(white: 1, alpha: 0.85), .shadow: shadow])
            let titleLine = CTLineCreateWithAttributedString(title)
            let subtitleLine = CTLineCreateWithAttributedString(subtitle)
            let titleBounds = CTLineGetImageBounds(titleLine, ctx)
            let subtitleBounds = CTLineGetImageBounds(subtitleLine, ctx)
            var logoHeight: CGFloat = 0
            if let logoImage {
                logoHeight = size.height * 0.16
                let width = logoHeight * CGFloat(logoImage.width) / CGFloat(max(1, logoImage.height))
                let logoRect = CGRect(x: size.width / 2 - width / 2, y: size.height * 0.58, width: width, height: logoHeight)
                ctx.draw(logoImage, in: logoRect)
            }
            let centerY = size.height * (logoImage == nil ? 0.5 : 0.44)
            let gap = size.height * 0.03
            let titleY = centerY + (card.subtitle.isEmpty ? -titleBounds.height / 2 : gap / 2)
            ctx.textPosition = CGPoint(x: size.width / 2 - titleBounds.width / 2 - titleBounds.minX, y: titleY - titleBounds.minY)
            CTLineDraw(titleLine, ctx)
            if !card.subtitle.isEmpty {
                ctx.textPosition = CGPoint(
                    x: size.width / 2 - subtitleBounds.width / 2 - subtitleBounds.minX, y: centerY - gap / 2 - subtitleBounds.height - subtitleBounds.minY)
                CTLineDraw(subtitleLine, ctx)
            }
        }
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
