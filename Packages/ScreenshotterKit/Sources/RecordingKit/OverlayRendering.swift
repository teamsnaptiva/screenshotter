import AnnotationKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws a video overlay's annotations into a transparent PNG stored in the project, so every export composites the
/// same picture without redrawing annotations.
@MainActor
public enum OverlayRendering {
    /// Annotations that make sense on a moving picture: blur, pixelate and magnifier act on a still image's pixels, and
    /// image layers keep their pictures in the screenshot document.
    public static func isSupported(_ annotation: Annotation) -> Bool {
        isSupported(annotation.kind)
    }

    public static func isSupported(_ kind: AnnotationKind) -> Bool {
        switch kind {
        case .blur, .pixelate, .magnifier, .image: false
        default: true
        }
    }

    /// Renders `overlay` and writes it next to the project's other assets.
    public static func save(_ overlay: VideoOverlay, in project: StudioProject) throws {
        let manifest = project.manifest
        let width = max(1, manifest.screenWidth)
        let height = max(1, manifest.screenHeight)
        let pointsPerPixel = CGFloat(max(0.0001, manifest.pointsPerPixel))
        // A small transparent stand-in with the recording's aspect ratio: annotations never draw it, but spotlights dim
        // the document's bounds, which must match the recording.
        let reduction = 8
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let blank = CGContext(
                data: nil, width: max(1, width / reduction), height: max(1, height / reduction), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage(),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        // Annotations use points with a top-left origin, like the screenshot editor.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1 / pointsPerPixel, y: -1 / pointsPerPixel)
        let document = AnnotationDocument(
            baseImage: blank, scale: 1 / (CGFloat(reduction) * pointsPerPixel), annotations: overlay.annotations.filter(isSupported))
        AnnotationRenderer().drawAnnotations(of: document, in: context)
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        let url = project.overlayImageURL(overlay.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Removes an overlay's picture.
    public static func remove(_ id: UUID, in project: StudioProject) {
        try? FileManager.default.removeItem(at: project.overlayImageURL(id))
    }
}
