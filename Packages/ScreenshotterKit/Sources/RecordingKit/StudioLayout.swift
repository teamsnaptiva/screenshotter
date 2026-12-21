import AnnotationKit
import CoreGraphics

/// Where the screen and the camera sit for one camera arrangement, in output pixels with a top-left origin.
public struct ArrangementGeometry: Equatable, Sendable {
    /// The screen recording's area, including a device frame's chrome.
    public var screenFrame: CGRect
    /// Where the recorded pixels go inside `screenFrame`.
    public var contentRect: CGRect
    public var screenAlpha: CGFloat
    public var cameraRect: CGRect
    public var cameraCornerRadius: CGFloat
    public var cameraAlpha: CGFloat

    /// Blends two geometries (`progress` 0 → `self`, 1 → `other`).
    public func interpolated(to other: ArrangementGeometry, progress: CGFloat) -> ArrangementGeometry {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        func mix(_ a: CGRect, _ b: CGRect) -> CGRect {
            CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
        }
        return ArrangementGeometry(
            screenFrame: mix(screenFrame, other.screenFrame), contentRect: mix(contentRect, other.contentRect),
            screenAlpha: mix(screenAlpha, other.screenAlpha), cameraRect: mix(cameraRect, other.cameraRect),
            cameraCornerRadius: mix(cameraCornerRadius, other.cameraCornerRadius), cameraAlpha: mix(cameraAlpha, other.cameraAlpha))
    }
}

/// Geometry of an exported studio frame, in output pixels with a top-left origin.
public struct StudioLayout: Equatable, Sendable {
    /// Size of the exported frame.
    public var canvasSize: CGSize
    /// The screen area (with any device frame) for the bubble and hidden-camera arrangements.
    public var screenRect: CGRect
    /// Where recorded pixels go inside `screenRect` (smaller than it when a device frame adds chrome).
    public var contentRect: CGRect
    public var screenCornerRadius: CGFloat
    public var screenShadowRadius: CGFloat
    /// Output pixels per pixel of the recorded screen (at zoom 1, bubble arrangement).
    public var screenScale: CGFloat
    /// Camera bubble frame, or nil without a camera.
    public var cameraRect: CGRect?
    public var cameraCornerRadius: CGFloat
    public var deviceFrame: DeviceFrame
    /// Output pixels per layout unit (a 1280-pixel-wide recording's pixel): scales paddings, badges and captions.
    public var unit: CGFloat

    /// Paddings and radii are designed for a 1280-pixel-wide recording and scale with the recording's size.
    static let referenceWidth: CGFloat = 1280

    /// Lays out a frame for `manifest` and `edit`, scaled to fit `preset` (or exactly `maximumSize` when given).
    public init(manifest: StudioManifest, edit: StudioEdit, preset: VideoSizePreset = .native, maximumSize: CGSize? = nil) {
        let screen = manifest.screenSize
        let baseUnit = max(0.25, screen.width / Self.referenceWidth)
        let frame = edit.frame
        var style = frame
        style.padding = frame.padding * baseUnit
        // A laptop frame needs room for its bezel and base.
        if edit.deviceFrame == .laptop, frame.isEnabled { style.padding += screen.width * 0.06 }
        // A browser frame adds its toolbar above the recording, so the recording keeps its proportions.
        var framed = screen
        if edit.deviceFrame == .browser, frame.isEnabled { framed.height += screen.width * Self.toolbarFraction }
        let layout = style.layout(imageSize: framed)
        var canvas = layout.canvasSize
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
        var imageRect = CGRect(
            x: offset.x + layout.imageRect.minX * scale, y: offset.y + layout.imageRect.minY * scale, width: layout.imageRect.width * scale,
            height: layout.imageRect.height * scale)
        if edit.deviceFrame == .laptop, frame.isEnabled {
            // Lift the screen so the base fits below it.
            imageRect.origin.y -= imageRect.height * 0.03
        }
        canvasSize = canvas
        screenRect = imageRect
        deviceFrame = frame.isEnabled ? edit.deviceFrame : .none
        contentRect = Self.contentRect(in: imageRect, frame: deviceFrame)
        screenScale = contentRect.width / max(1, screen.width)
        unit = baseUnit * scale
        screenCornerRadius = frame.isEnabled ? frame.cornerRadius * baseUnit * scale : 0
        screenShadowRadius = frame.isEnabled ? frame.shadowRadius * baseUnit * scale : 0

        // A camera turned off in the inspector takes no place in any arrangement.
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

    /// A browser toolbar's height as a fraction of the frame's width.
    static let toolbarFraction: CGFloat = 0.035

    /// Height of a browser frame's toolbar for a frame of `rect`'s width.
    static func toolbarHeight(for rect: CGRect) -> CGFloat { rect.width * toolbarFraction }

    static func contentRect(in rect: CGRect, frame: DeviceFrame) -> CGRect {
        switch frame {
        case .none, .laptop:
            return rect
        case .browser:
            let toolbar = toolbarHeight(for: rect)
            return CGRect(x: rect.minX, y: rect.minY + toolbar, width: rect.width, height: max(1, rect.height - toolbar))
        }
    }

    /// Screen and camera placement for a camera arrangement.
    public func geometry(for arrangement: CameraArrangement) -> ArrangementGeometry {
        let canvas = CGRect(origin: .zero, size: canvasSize)
        let bubble = cameraRect ?? CGRect(x: canvas.maxX, y: canvas.maxY, width: 0, height: 0)
        switch arrangement {
        case .bubble:
            return ArrangementGeometry(
                screenFrame: screenRect, contentRect: contentRect, screenAlpha: 1, cameraRect: bubble, cameraCornerRadius: cameraCornerRadius,
                cameraAlpha: cameraRect == nil ? 0 : 1)
        case .hidden:
            let shrunk = CGRect(x: bubble.midX, y: bubble.midY, width: 0, height: 0).insetBy(dx: -bubble.width * 0.2, dy: -bubble.height * 0.2)
            return ArrangementGeometry(
                screenFrame: screenRect, contentRect: contentRect, screenAlpha: 1, cameraRect: shrunk, cameraCornerRadius: cameraCornerRadius * 0.4,
                cameraAlpha: 0)
        case .fullscreen:
            // Without a camera picture the screen stays.
            guard cameraRect != nil else { return geometry(for: .bubble) }
            return ArrangementGeometry(
                screenFrame: screenRect, contentRect: contentRect, screenAlpha: 0, cameraRect: canvas, cameraCornerRadius: 0,
                cameraAlpha: cameraRect == nil ? 0 : 1)
        case .sideBySide:
            guard cameraRect != nil else { return geometry(for: .bubble) }
            let margin = min(canvasSize.width, canvasSize.height) * 0.05
            let screenArea = CGRect(x: margin, y: margin, width: canvasSize.width * 0.66 - margin * 1.5, height: canvasSize.height - margin * 2)
            let aspect = screenRect.width / max(1, screenRect.height)
            var frame = screenArea
            if screenArea.width / screenArea.height > aspect {
                frame.size.width = screenArea.height * aspect
            } else {
                frame.size.height = screenArea.width / aspect
            }
            frame.origin = CGPoint(x: screenArea.midX - frame.width / 2, y: screenArea.midY - frame.height / 2)
            let cameraArea = CGRect(
                x: canvasSize.width * 0.66 + margin * 0.5, y: margin, width: canvasSize.width * 0.34 - margin * 1.5, height: canvasSize.height - margin * 2)
            let cameraHeight = min(cameraArea.height, cameraArea.width * 4 / 3)
            let camera = CGRect(x: cameraArea.minX, y: cameraArea.midY - cameraHeight / 2, width: cameraArea.width, height: cameraHeight)
            return ArrangementGeometry(
                screenFrame: frame, contentRect: Self.contentRect(in: frame, frame: deviceFrame), screenAlpha: 1, cameraRect: camera,
                cameraCornerRadius: min(camera.width, camera.height) * 0.06, cameraAlpha: 1)
        }
    }
}
