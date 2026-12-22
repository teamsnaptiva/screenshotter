import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

/// Renders annotation documents with Core Graphics.
///
/// The same code path draws the on-screen canvas and the exported image, so what users see is exactly what they get.
/// All drawing methods expect a context whose CTM maps document points with the origin at the top-left (y down).
@MainActor
public final class AnnotationRenderer {
    private let ciContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: false])
    private var effectCache: [String: CGImage] = [:]
    private var effectCacheOrder: [String] = []
    private let effectCacheLimit = 48
    private var assetCache: [UUID: CGImage] = [:]

    public init() {}

    /// Drops cached effect and asset images (call when the base image changes or memory is low).
    public func purgeCaches() {
        effectCache.removeAll()
        effectCacheOrder.removeAll()
        assetCache.removeAll()
    }

    // MARK: - Whole document

    /// Draws the complete output (background, shadow, cropped image, annotations) into a context whose
    /// coordinate space is the output canvas in points (see `BeautifyStyle.layout`).
    public func drawDocument(
        _ document: AnnotationDocument,
        in ctx: CGContext,
        includeBeautify: Bool = true,
        hiddenAnnotationIDs: Set<UUID> = []
    ) {
        let crop = document.cropRect
        let beautify = includeBeautify ? document.beautify : .none
        let layout = beautify.layout(imageSize: crop.size)
        let deviceScale = Self.deviceScale(of: ctx)

        ctx.saveGState()
        if beautify.isEnabled {
            drawBackground(beautify.background, size: layout.canvasSize, in: ctx)
            let imagePath = CGPath(
                roundedRect: layout.imageRect,
                cornerWidth: min(beautify.cornerRadius, layout.imageRect.width / 2),
                cornerHeight: min(beautify.cornerRadius, layout.imageRect.height / 2),
                transform: nil
            )
            if beautify.shadowRadius > 0, beautify.shadowOpacity > 0 {
                ctx.saveGState()
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -beautify.shadowRadius * 0.35 * deviceScale),
                    blur: beautify.shadowRadius * deviceScale,
                    color: CGColor(gray: 0, alpha: beautify.shadowOpacity)
                )
                ctx.addPath(imagePath)
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.addPath(imagePath)
            ctx.clip()
        } else {
            ctx.clip(to: layout.imageRect)
        }
        ctx.translateBy(x: layout.imageRect.minX - crop.minX, y: layout.imageRect.minY - crop.minY)
        ctx.clip(to: crop)
        drawBaseImage(of: document, in: ctx)
        drawAnnotations(of: document, in: ctx, hiddenIDs: hiddenAnnotationIDs)
        ctx.restoreGState()
    }

    /// Renders the document into a new bitmap at the document's native scale (or `outputScale`).
    public func renderFlattened(_ document: AnnotationDocument, includeBeautify: Bool = true, outputScale: CGFloat? = nil) -> CGImage? {
        let scale = max(0.1, outputScale ?? document.scale)
        let beautify = includeBeautify ? document.beautify : .none
        let layout = beautify.layout(imageSize: document.cropRect.size)
        let width = Int((layout.canvasSize.width * scale).rounded())
        let height = Int((layout.canvasSize.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }

        let colorSpace = Self.bitmapColorSpace(for: document.baseImage)
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }

        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / layout.canvasSize.width, y: -CGFloat(height) / layout.canvasSize.height)
        drawDocument(document, in: ctx, includeBeautify: includeBeautify)
        return ctx.makeImage()
    }

    // MARK: - Base image

    /// Draws the full base image at `document.imageBounds`.
    public func drawBaseImage(of document: AnnotationDocument, in ctx: CGContext) {
        Self.drawImage(document.baseImage, in: document.imageBounds, context: ctx)
    }

    // MARK: - Annotations

    /// Draws all visible annotations. Redactions (blur/pixelate) are painted first because they operate on the
    /// base image only, then spotlights dim the image, then the remaining annotations in z-order.
    public func drawAnnotations(of document: AnnotationDocument, in ctx: CGContext, hiddenIDs: Set<UUID> = []) {
        let visible = document.annotations.filter { !$0.isHidden && !hiddenIDs.contains($0.id) }
        guard !visible.isEmpty else { return }

        withAppKitContext(ctx) {
            for annotation in visible where annotation.shape.isRedaction {
                draw(annotation, in: ctx, document: document)
            }
            let spotlights = visible.filter { $0.kind == .spotlight }
            if !spotlights.isEmpty {
                drawSpotlights(spotlights, in: ctx, bounds: document.imageBounds)
            }
            for annotation in visible where !annotation.shape.isRedaction && annotation.kind != .spotlight {
                draw(annotation, in: ctx, document: document)
            }
        }
    }

    /// Draws a single annotation (spotlights are drawn as an outline only; their dimming is document-wide).
    public func draw(_ annotation: Annotation, in ctx: CGContext, document: AnnotationDocument) {
        let style = annotation.style
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let usesLayer = style.opacity < 0.999
        if usesLayer {
            ctx.setAlpha(style.opacity)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if usesLayer { ctx.endTransparencyLayer() } }

        let deviceScale = Self.deviceScale(of: ctx)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch annotation.shape {
        case .rectangle(let rect):
            let radius = min(style.cornerRadius, min(rect.width, rect.height) / 2)
            let path = CGPath(roundedRect: rect, cornerWidth: max(0, radius), cornerHeight: max(0, radius), transform: nil)
            paintShape(path, style: style, in: ctx, deviceScale: deviceScale)

        case .ellipse(let rect):
            paintShape(CGPath(ellipseIn: rect, transform: nil), style: style, in: ctx, deviceScale: deviceScale)

        case .line(let start, let end):
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.setStrokeColor(style.color.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()

        case .arrow(let start, let end, let control):
            drawArrow(start: start, end: end, control: control, style: style, in: ctx, deviceScale: deviceScale)

        case .freehand(let points):
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.setStrokeColor(style.color.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.addPath(Self.smoothPath(points))
            ctx.strokePath()

        case .highlighter(let points):
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(style.color.withAlpha(0.45 * style.color.alpha).cgColor)
            ctx.setLineWidth(HighlighterGeometry.width(for: style))
            ctx.setLineCap(.square)
            ctx.addPath(Self.smoothPath(points))
            ctx.strokePath()

        case .text(let origin, let string):
            drawText(string, origin: origin, style: style, in: ctx, deviceScale: deviceScale)

        case .counter(let center, let number):
            drawCounter(number, center: center, style: style, in: ctx, deviceScale: deviceScale)

        case .blur(let rect):
            drawEffect(.blur, rect: rect, intensity: style.intensity, document: document, in: ctx)

        case .pixelate(let rect):
            drawEffect(.pixelate, rect: rect, intensity: style.intensity, document: document, in: ctx)

        case .spotlight:
            break

        case .magnifier(let rect):
            drawMagnifier(rect: rect, style: style, document: document, in: ctx, deviceScale: deviceScale)

        case .stamp(let center, let symbol):
            let side = TextLayout.stampSide(for: style)
            let font = NSFont.systemFont(ofSize: side * 0.78)
            let attributed = NSAttributedString(string: symbol, attributes: [.font: font])
            let size = attributed.size()
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            withAppKitContext(ctx) {
                attributed.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
            }

        case .image(let rect, let assetID):
            if let image = assetImage(assetID, document: document) {
                applyShadow(style, ctx: ctx, deviceScale: deviceScale)
                Self.drawImage(image, in: rect, context: ctx)
            }

        case .ruler(let start, let end):
            drawRuler(start: start, end: end, style: style, document: document, in: ctx, deviceScale: deviceScale)
        }
    }

    // MARK: - Shapes

    private func paintShape(_ path: CGPath, style: AnnotationStyle, in ctx: CGContext, deviceScale: CGFloat) {
        switch style.fill {
        case .stroke:
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.addPath(path)
            ctx.setStrokeColor(style.color.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.strokePath()
        case .fill:
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.addPath(path)
            ctx.setFillColor(style.color.cgColor)
            ctx.fillPath()
        case .strokeAndTint:
            ctx.addPath(path)
            ctx.setFillColor(style.color.withAlpha(style.color.alpha * 0.2).cgColor)
            ctx.fillPath()
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.addPath(path)
            ctx.setStrokeColor(style.color.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.strokePath()
        }
    }

    private func applyShadow(_ style: AnnotationStyle, ctx: CGContext, deviceScale: CGFloat) {
        guard style.shadow else { return }
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1 * deviceScale),
            blur: 4 * deviceScale,
            color: CGColor(gray: 0, alpha: 0.35)
        )
    }

    private func drawArrow(start: CGPoint, end: CGPoint, control: CGPoint?, style: AnnotationStyle, in ctx: CGContext, deviceScale: CGFloat) {
        let lineWidth = style.lineWidth
        let headLength = ArrowGeometry.headLength(lineWidth: lineWidth)
        let headWidth = ArrowGeometry.headWidth(lineWidth: lineWidth)
        let samples = control.map { Geometry.sampleQuad(start, $0, end, segments: 32) } ?? [start, end]
        let totalLength = zip(samples, samples.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        guard totalLength > 0.5 else { return }

        let effectiveHead = min(headLength, totalLength * 0.6)
        let effectiveWidth = headWidth * (effectiveHead / headLength)
        let style = style
        let hasEndHead = style.arrowHead != .none
        let hasStartHead = style.arrowHead == .double
        let filled = style.arrowHead == .filled || style.arrowHead == .double

        // Shaft, trimmed so it does not poke through filled heads.
        var shaft = samples
        if filled, hasEndHead { shaft = Self.trim(shaft, fromEnd: effectiveHead * 0.7) }
        if filled, hasStartHead { shaft = Self.trim(shaft.reversed(), fromEnd: effectiveHead * 0.7).reversed() }

        applyShadow(style, ctx: ctx, deviceScale: deviceScale)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(style.color.cgColor)
        ctx.setFillColor(style.color.cgColor)
        ctx.setLineWidth(lineWidth)
        if shaft.count > 1 {
            ctx.addLines(between: shaft)
            ctx.strokePath()
        }

        func head(tip: CGPoint, from previous: CGPoint) {
            let direction = (tip - previous)
            let length = max(direction.length, .ulpOfOne)
            let unit = direction / length
            let perpendicular = CGPoint(x: -unit.y, y: unit.x)
            let base = tip - unit * effectiveHead
            let left = base + perpendicular * (effectiveWidth / 2)
            let right = base - perpendicular * (effectiveWidth / 2)
            if filled {
                let notch = tip - unit * (effectiveHead * 0.78)
                ctx.move(to: tip)
                ctx.addLine(to: left)
                ctx.addLine(to: notch)
                ctx.addLine(to: right)
                ctx.closePath()
                ctx.setLineWidth(max(1, lineWidth * 0.35))
                ctx.drawPath(using: .fillStroke)
            } else {
                ctx.setLineWidth(lineWidth)
                ctx.move(to: left)
                ctx.addLine(to: tip)
                ctx.addLine(to: right)
                ctx.strokePath()
            }
        }

        if hasEndHead { head(tip: end, from: Self.point(along: samples, distanceFromEnd: effectiveHead)) }
        if hasStartHead { head(tip: start, from: Self.point(along: samples.reversed(), distanceFromEnd: effectiveHead)) }
        ctx.endTransparencyLayer()
    }

    private func drawText(_ string: String, origin: CGPoint, style: AnnotationStyle, in ctx: CGContext, deviceScale: CGFloat) {
        let frame = TextLayout.frame(origin: origin, string: string, style: style)
        let padding = TextLayout.padding(for: style)
        if style.textBackground == .pill {
            ctx.saveGState()
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            let radius = min(frame.height / 2, style.fontSize * 0.45)
            ctx.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(style.color.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        } else if style.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -1 * deviceScale), blur: 3 * deviceScale, color: CGColor(gray: 0, alpha: 0.3))
        }
        let attributed = NSAttributedString(string: string, attributes: TextLayout.attributes(for: style))
        withAppKitContext(ctx) {
            attributed.draw(
                with: CGRect(x: frame.minX + padding.width, y: frame.minY + padding.height, width: frame.width, height: frame.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private func drawCounter(_ number: Int, center: CGPoint, style: AnnotationStyle, in ctx: CGContext, deviceScale: CGFloat) {
        let radius = TextLayout.counterRadius(for: style)
        let path = TextLayout.counterPath(center: center, style: style)
        let contrast = style.color.contrastingForeground
        let numberColor: RGBAColor

        switch style.counterFill {
        case .filled:
            ctx.saveGState()
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.addPath(path)
            ctx.setFillColor(style.color.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(TextLayout.counterPath(center: center, style: style, inset: radius * 0.05))
            ctx.setStrokeColor(contrast.withAlpha(0.9).cgColor)
            ctx.setLineWidth(max(1.5, radius * 0.1))
            ctx.strokePath()
            numberColor = contrast
        case .outlined:
            let lineWidth = max(2, radius * 0.14)
            ctx.saveGState()
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            ctx.addPath(path)
            ctx.setFillColor(contrast.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(TextLayout.counterPath(center: center, style: style, inset: lineWidth / 2))
            ctx.setStrokeColor(style.color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
            numberColor = style.color
        case .numberOnly:
            numberColor = style.color
        }

        let label = style.counterNumbering.label(for: number)
        let fontSize = radius * (label.count > 2 ? 0.8 : 1.05) * (style.counterFill == .numberOnly ? 1.35 : 1)
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
        let attributed = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: numberColor.nsColor])
        let size = attributed.size()
        let origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)

        // Fit wide labels such as WW and XXXVIII without changing the badge or its hit area.
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let maxWidth = radius * (style.counterFill == .numberOnly ? 2 : 1.55)
        if style.counterNumbering != .decimal && size.width > maxWidth {
            let scale = maxWidth / size.width
            ctx.translateBy(x: center.x, y: center.y)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -center.x, y: -center.y)
        }
        if style.counterFill == .numberOnly {
            // A contrasting edge keeps the bare number readable on busy backgrounds.
            ctx.saveGState()
            applyShadow(style, ctx: ctx, deviceScale: deviceScale)
            let edge = NSAttributedString(
                string: label,
                attributes: [.font: font, .strokeColor: contrast.nsColor, .strokeWidth: 12.0])
            withAppKitContext(ctx) { edge.draw(at: origin) }
            ctx.restoreGState()
        }
        withAppKitContext(ctx) {
            attributed.draw(at: origin)
        }
    }

    private func drawSpotlights(_ spotlights: [Annotation], in ctx: CGContext, bounds: CGRect) {
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let dimAlpha = spotlights.map { 0.6 * $0.style.opacity }.max() ?? 0.6
        ctx.setFillColor(CGColor(gray: 0, alpha: dimAlpha))
        ctx.fill(bounds)
        ctx.setBlendMode(.clear)
        for spotlight in spotlights {
            guard case .spotlight(let rect, let elliptical) = spotlight.shape else { continue }
            if elliptical {
                ctx.fillEllipse(in: rect)
            } else {
                let radius = min(spotlight.style.cornerRadius, min(rect.width, rect.height) / 2)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: max(0, radius), cornerHeight: max(0, radius), transform: nil))
                ctx.fillPath()
            }
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func drawMagnifier(rect: CGRect, style: AnnotationStyle, document: AnnotationDocument, in ctx: CGContext, deviceScale: CGFloat) {
        guard rect.width > 2, rect.height > 2 else { return }
        let zoom = Self.magnification(for: style)
        let sourceSize = CGSize(width: rect.width / zoom, height: rect.height / zoom)
        let source = CGRect(x: rect.midX - sourceSize.width / 2, y: rect.midY - sourceSize.height / 2, width: sourceSize.width, height: sourceSize.height)

        ctx.saveGState()
        applyShadow(AnnotationStyle(shadow: true), ctx: ctx, deviceScale: deviceScale)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: rect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()
        ctx.interpolationQuality = .medium
        // Map the source region onto the magnifier circle.
        let scaleX = rect.width / source.width
        let scaleY = rect.height / source.height
        ctx.translateBy(x: rect.minX - source.minX * scaleX, y: rect.minY - source.minY * scaleY)
        ctx.scaleBy(x: scaleX, y: scaleY)
        drawBaseImage(of: document, in: ctx)
        ctx.restoreGState()

        ctx.setStrokeColor(style.color.cgColor)
        ctx.setLineWidth(style.lineWidth)
        ctx.strokeEllipse(in: rect)
    }

    private func drawRuler(start: CGPoint, end: CGPoint, style: AnnotationStyle, document: AnnotationDocument, in ctx: CGContext, deviceScale: CGFloat) {
        let delta = end - start
        let length = delta.length
        guard length > 0.5 else { return }
        let unit = delta / length
        let perpendicular = CGPoint(x: -unit.y, y: unit.x)
        let tick = max(6, style.lineWidth * 2.5)
        let width = max(1, style.lineWidth * 0.6)

        ctx.saveGState()
        applyShadow(style, ctx: ctx, deviceScale: deviceScale)
        ctx.setStrokeColor(style.color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.butt)
        ctx.move(to: start); ctx.addLine(to: end)
        for point in [start, end] {
            ctx.move(to: point + perpendicular * tick)
            ctx.addLine(to: point - perpendicular * tick)
        }
        ctx.strokePath()
        ctx.restoreGState()

        let pixels = Int((length * document.scale).rounded())
        let dx = Int((abs(delta.x) * document.scale).rounded())
        let dy = Int((abs(delta.y) * document.scale).rounded())
        let label = (dx == 0 || dy == 0) ? "\(pixels) px" : "\(pixels) px  (\(dx) × \(dy))"
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(11, min(18, style.fontSize * 0.6)), weight: .semibold)
        let attributed = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: style.color.contrastingForeground.nsColor])
        let size = attributed.size()
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let offset = perpendicular * (tick + size.height / 2 + 4) * (perpendicular.y > 0 ? -1 : 1)
        let center = mid + offset
        let pill = CGRect(x: center.x - size.width / 2 - 6, y: center.y - size.height / 2 - 2, width: size.width + 12, height: size.height + 4)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        ctx.setFillColor(style.color.cgColor)
        ctx.fillPath()
        withAppKitContext(ctx) {
            attributed.draw(at: CGPoint(x: pill.minX + 6, y: pill.minY + 2))
        }
    }

    // MARK: - Effects

    enum Effect: String { case blur, pixelate }

    private func drawEffect(_ effect: Effect, rect: CGRect, intensity: CGFloat, document: AnnotationDocument, in ctx: CGContext) {
        let pixelBounds = CGRect(x: 0, y: 0, width: document.baseImage.width, height: document.baseImage.height)
        let pixelRect = rect.standardized.pixelRect(scale: document.scale).intersection(pixelBounds)
        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 else { return }
        let key = "\(effect.rawValue)|\(ObjectIdentifier(document.baseImage).hashValue)|\(pixelRect.debugDescription)|\(intensity)"
        let image: CGImage
        if let cached = effectCache[key] {
            image = cached
        } else {
            guard let rendered = renderEffect(effect, pixelRect: pixelRect, intensity: intensity, document: document) else { return }
            storeEffect(rendered, key: key)
            image = rendered
        }
        let target = pixelRect.scaled(by: 1 / document.scale)
        Self.drawImage(image, in: target, context: ctx)
    }

    private func renderEffect(_ effect: Effect, pixelRect: CGRect, intensity: CGFloat, document: AnnotationDocument) -> CGImage? {
        guard let cropped = document.baseImage.cropping(to: pixelRect) else { return nil }
        let input = CIImage(cgImage: cropped)
        let extent = input.extent
        let output: CIImage
        switch effect {
        case .blur:
            output = input.clampedToExtent().applyingGaussianBlur(sigma: Double(max(1, intensity) * document.scale)).cropped(to: extent)
        case .pixelate:
            let filter = CIFilter.pixellate()
            filter.inputImage = input.clampedToExtent()
            filter.scale = Float(max(3, intensity) * document.scale)
            filter.center = CGPoint(x: extent.minX, y: extent.maxY)
            guard let result = filter.outputImage else { return nil }
            output = result.cropped(to: extent)
        }
        return ciContext.createCGImage(output, from: extent, format: .BGRA8, colorSpace: cropped.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB))
    }

    private func storeEffect(_ image: CGImage, key: String) {
        effectCache[key] = image
        effectCacheOrder.append(key)
        while effectCacheOrder.count > effectCacheLimit {
            let evicted = effectCacheOrder.removeFirst()
            effectCache[evicted] = nil
        }
    }

    private func assetImage(_ id: UUID, document: AnnotationDocument) -> CGImage? {
        if let cached = assetCache[id] { return cached }
        guard let data = document.assets[id],
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        assetCache[id] = image
        return image
    }

    // MARK: - Background

    private func drawBackground(_ background: BeautifyBackground, size: CGSize, in ctx: CGContext) {
        let rect = CGRect(origin: .zero, size: size)
        switch background {
        case .transparent:
            break
        case .wallpaper(let id):
            if let image = Wallpaper.named(id)?.image(size: CGSize(width: size.width * ctx.ctm.a, height: size.height * abs(ctx.ctm.d))) {
                ctx.draw(image, in: rect)
            }
        case .solid(let color):
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
        case .gradient(let start, let end, let angle):
            guard
                let gradient = CGGradient(
                    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                    colors: [start.cgColor, end.cgColor] as CFArray,
                    locations: [0, 1]
                )
            else { return }
            let radians = angle * .pi / 180
            let dx = cos(radians), dy = sin(radians)
            let half = (abs(dx) * size.width + abs(dy) * size.height) / 2
            let center = rect.center
            let from = CGPoint(x: center.x - dx * half, y: center.y - dy * half)
            let to = CGPoint(x: center.x + dx * half, y: center.y + dy * half)
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
        }
    }

    // MARK: - Helpers

    /// Magnification factor for the magnifier tool derived from `style.intensity`.
    public static func magnification(for style: AnnotationStyle) -> CGFloat {
        min(6, max(1.5, style.intensity / 6))
    }

    /// Converts a freehand point list into a smooth Catmull-Rom spline path.
    public static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 1 else {
            path.addLine(to: first)
            return path
        }
        guard points.count > 2 else {
            path.addLine(to: points[1])
            return path
        }
        for index in 0..<(points.count - 1) {
            let p0 = points[max(0, index - 1)]
            let p1 = points[index]
            let p2 = points[index + 1]
            let p3 = points[min(points.count - 1, index + 2)]
            let c1 = p1 + (p2 - p0) / 6
            let c2 = p2 - (p3 - p1) / 6
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    /// Draws `image` into `rect` in a y-down context without flipping it.
    public static func drawImage(_ image: CGImage, in rect: CGRect, context ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    static func deviceScale(of ctx: CGContext) -> CGFloat {
        let transform = ctx.userSpaceToDeviceSpaceTransform
        let scale = hypot(transform.a, transform.b)
        return scale > 0 ? scale : 1
    }

    static func bitmapColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb, space.supportsOutput {
            return space
        }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    private static func trim(_ points: [CGPoint], fromEnd distance: CGFloat) -> [CGPoint] {
        guard points.count > 1, distance > 0 else { return points }
        var remaining = distance
        var result = points
        while result.count > 1 {
            let last = result[result.count - 1]
            let previous = result[result.count - 2]
            let segment = last.distance(to: previous)
            if segment > remaining {
                let t = (segment - remaining) / segment
                result[result.count - 1] = previous + (last - previous) * t
                return result
            }
            remaining -= segment
            result.removeLast()
        }
        return result
    }

    private static func point(along points: [CGPoint], distanceFromEnd distance: CGFloat) -> CGPoint {
        let trimmed = trim(points, fromEnd: distance)
        return trimmed.last ?? points.first ?? .zero
    }

    private func withAppKitContext(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}
