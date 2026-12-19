import AnnotationKit
import CoreGraphics

/// Geometry of an exported studio frame, in output pixels with a top-left origin.
public struct StudioLayout: Equatable, Sendable {
    /// Size of the exported frame.
    public var canvasSize: CGSize
    /// Where the screen recording is drawn.
    public var screenRect: CGRect
    public var screenCornerRadius: CGFloat
    public var screenShadowRadius: CGFloat
    /// Output pixels per pixel of the recorded screen (at zoom 1).
    public var screenScale: CGFloat
    /// Camera bubble frame, or nil without a visible camera.
    public var cameraRect: CGRect?
    public var cameraCornerRadius: CGFloat

    /// Paddings and radii are designed for a 1280-pixel-wide recording and scale with the recording's size.
    static let referenceWidth: CGFloat = 1280

    /// Lays out a frame for `manifest` and `edit`, scaled to fit `preset` (or exactly `maximumSize` when given).
    public init(manifest: StudioManifest, edit: StudioEdit, preset: VideoSizePreset = .native, maximumSize: CGSize? = nil) {
        let screen = manifest.screenSize
        let unit = max(0.25, screen.width / Self.referenceWidth)
        let frame = edit.frame
        // Frame styling in recording pixels.
        var style = frame
        style.padding = frame.padding * unit
        let layout = style.layout(imageSize: screen)
        var canvas = layout.canvasSize
        var imageRect = layout.imageRect
        if let maximumSize {
            let factor = min(maximumSize.width / canvas.width, maximumSize.height / canvas.height)
            canvas = CGSize(width: canvas.width * factor, height: canvas.height * factor)
        } else {
            canvas = preset.fit(canvas, upscale: true)
        }
        // Video encoders need even dimensions.
        canvas = CGSize(width: max(2, CGFloat(Int(canvas.width.rounded()) & ~1)), height: max(2, CGFloat(Int(canvas.height.rounded()) & ~1)))
        let scale = min(canvas.width / layout.canvasSize.width, canvas.height / layout.canvasSize.height)
        let offset = CGPoint(
            x: (canvas.width - layout.canvasSize.width * scale) / 2, y: (canvas.height - layout.canvasSize.height * scale) / 2)
        imageRect = CGRect(
            x: offset.x + imageRect.minX * scale, y: offset.y + imageRect.minY * scale, width: imageRect.width * scale,
            height: imageRect.height * scale)
        canvasSize = canvas
        screenRect = imageRect
        screenScale = scale
        screenCornerRadius = frame.isEnabled ? frame.cornerRadius * unit * scale : 0
        screenShadowRadius = frame.isEnabled ? frame.shadowRadius * unit * scale : 0

        if manifest.hasCamera, edit.camera.isVisible {
            let shorter = min(canvasSize.width, canvasSize.height)
            let side = (shorter * edit.camera.style.size.fraction).rounded()
            let margin = (shorter * edit.camera.margin).rounded()
            let x: CGFloat
            let y: CGFloat
            switch edit.camera.corner {
            case .bottomRight: (x, y) = (canvasSize.width - side - margin, canvasSize.height - side - margin)
            case .bottomLeft: (x, y) = (margin, canvasSize.height - side - margin)
            case .topRight: (x, y) = (canvasSize.width - side - margin, margin)
            case .topLeft: (x, y) = (margin, margin)
            }
            cameraRect = CGRect(x: x, y: y, width: side, height: side)
            cameraCornerRadius = edit.camera.style.cornerRadius(side: side)
        } else {
            cameraRect = nil
            cameraCornerRadius = 0
        }
    }
}
