import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AnnotationKit

/// Renders every annotation kind and compares the output with reference images in `__Snapshots__`.
///
/// Missing references are recorded on first run. Set `RECORD_SNAPSHOTS=1` to re-record after intentional changes.
/// Comparison tolerates small antialiasing differences between GPUs and OS versions.
@MainActor
@Suite("Renderer snapshots", .serialized)
struct RendererSnapshotTests {
    let renderer = AnnotationRenderer()

    nonisolated static let cases: [(String, Annotation)] = {
        let red = AnnotationStyle(color: .red, lineWidth: 4)
        return [
            ("rectangle", Annotation(shape: .rectangle(CGRect(x: 20, y: 15, width: 120, height: 60)), style: red)),
            (
                "rectangle-filled",
                Annotation(shape: .rectangle(CGRect(x: 20, y: 15, width: 120, height: 60)), style: AnnotationStyle(color: .blue, fill: .fill))
            ),
            (
                "rectangle-tint",
                Annotation(shape: .rectangle(CGRect(x: 20, y: 15, width: 120, height: 60)), style: AnnotationStyle(color: .green, fill: .strokeAndTint))
            ),
            ("ellipse", Annotation(shape: .ellipse(CGRect(x: 30, y: 15, width: 120, height: 70)), style: red)),
            ("line", Annotation(shape: .line(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 180, y: 100)), style: red)),
            ("arrow", Annotation(shape: .arrow(start: CGPoint(x: 20, y: 90), end: CGPoint(x: 170, y: 25), control: nil), style: red)),
            ("arrow-curved", Annotation(shape: .arrow(start: CGPoint(x: 20, y: 90), end: CGPoint(x: 170, y: 90), control: CGPoint(x: 95, y: -20)), style: red)),
            (
                "arrow-double",
                Annotation(
                    shape: .arrow(start: CGPoint(x: 20, y: 60), end: CGPoint(x: 180, y: 60), control: nil),
                    style: AnnotationStyle(color: .orange, arrowHead: .double))
            ),
            (
                "arrow-open",
                Annotation(
                    shape: .arrow(start: CGPoint(x: 20, y: 60), end: CGPoint(x: 180, y: 60), control: nil),
                    style: AnnotationStyle(color: .purple, arrowHead: .open))
            ),
            (
                "pen",
                Annotation(
                    shape: .freehand([CGPoint(x: 20, y: 80), CGPoint(x: 50, y: 30), CGPoint(x: 90, y: 90), CGPoint(x: 140, y: 20), CGPoint(x: 180, y: 70)]),
                    style: red)
            ),
            (
                "highlighter",
                Annotation(
                    shape: .highlighter([CGPoint(x: 20, y: 60), CGPoint(x: 180, y: 60)]), style: AnnotationStyle(color: .yellow, lineWidth: 5, shadow: false))
            ),
            ("text", Annotation(shape: .text(origin: CGPoint(x: 20, y: 30), string: "Hello"), style: AnnotationStyle(color: .red, fontSize: 28))),
            (
                "text-pill",
                Annotation(
                    shape: .text(origin: CGPoint(x: 20, y: 30), string: "Pill"), style: AnnotationStyle(color: .blue, fontSize: 28, textBackground: .pill))
            ),
            (
                "text-outline",
                Annotation(
                    shape: .text(origin: CGPoint(x: 20, y: 30), string: "Outline"),
                    style: AnnotationStyle(color: .yellow, fontSize: 28, textBackground: .outline))
            ),
            ("counter", Annotation(shape: .counter(center: CGPoint(x: 100, y: 60), number: 7), style: AnnotationStyle(color: .red, fontSize: 24))),
            (
                "counter-roman",
                Annotation(
                    shape: .counter(center: CGPoint(x: 100, y: 60), number: 38),
                    style: AnnotationStyle(color: .blue, fontSize: 52, counterNumbering: .roman))
            ),
            (
                "counter-rounded-outlined",
                Annotation(
                    shape: .counter(center: CGPoint(x: 100, y: 60), number: 2),
                    style: AnnotationStyle(color: .blue, fontSize: 24, counterShape: .roundedSquare, counterFill: .outlined))
            ),
            (
                "counter-square-filled",
                Annotation(
                    shape: .counter(center: CGPoint(x: 100, y: 60), number: 12),
                    style: AnnotationStyle(color: .green, fontSize: 24, counterShape: .square, counterFill: .filled))
            ),
            (
                "counter-number-only",
                Annotation(
                    shape: .counter(center: CGPoint(x: 100, y: 60), number: 3),
                    style: AnnotationStyle(color: .orange, fontSize: 24, counterFill: .numberOnly))
            ),
            ("blur", Annotation(shape: .blur(CGRect(x: 40, y: 20, width: 120, height: 80)), style: AnnotationStyle(intensity: 8))),
            ("pixelate", Annotation(shape: .pixelate(CGRect(x: 40, y: 20, width: 120, height: 80)), style: AnnotationStyle(intensity: 7))),
            ("spotlight", Annotation(shape: .spotlight(CGRect(x: 50, y: 30, width: 90, height: 60), elliptical: true), style: AnnotationStyle(shadow: false))),
            (
                "magnifier",
                Annotation(shape: .magnifier(CGRect(x: 60, y: 20, width: 80, height: 80)), style: AnnotationStyle(color: .white, lineWidth: 3, intensity: 18))
            ),
            ("ruler", Annotation(shape: .ruler(start: CGPoint(x: 20, y: 70), end: CGPoint(x: 180, y: 70)), style: AnnotationStyle(color: .blue, lineWidth: 3))),
        ]
    }()

    @Test(arguments: cases.map(\.0))
    func annotationSnapshot(name: String) throws {
        let annotation = try #require(Self.cases.first { $0.0 == name }?.1)
        var document = AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 1)
        document.annotations = [annotation]
        let image = try #require(renderer.renderFlattened(document))
        #expect(image.width == 200 && image.height == 120)
        try assertSnapshot(image, named: name)
        // Every annotation must actually change the image.
        let base = try #require(renderer.renderFlattened(AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 1)))
        #expect(Self.difference(image, base) > 0.001, "\(name) did not draw anything")
    }

    @Test func retinaRenderingDoublesPixels() throws {
        var document = AnnotationDocument(baseImage: makeTestImage(width: 400, height: 240), scale: 2)
        document.annotations = [Annotation(shape: .arrow(start: CGPoint(x: 20, y: 90), end: CGPoint(x: 170, y: 25), control: nil))]
        let image = try #require(renderer.renderFlattened(document))
        #expect(image.width == 400 && image.height == 240)
    }

    @Test func beautifiedOutput() throws {
        var document = AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 1)
        document.beautify = BeautifyStyle(
            isEnabled: true, background: BeautifyPreset.all[1].background, padding: 30, cornerRadius: 10, shadowRadius: 12, shadowOpacity: 0.4, aspect: .auto)
        let image = try #require(renderer.renderFlattened(document))
        #expect(image.width == 260 && image.height == 180)
        try assertSnapshot(image, named: "beautify")
    }

    @Test func croppedOutput() throws {
        let document = AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 1, cropRect: CGRect(x: 50, y: 20, width: 100, height: 60))
        let image = try #require(renderer.renderFlattened(document))
        #expect(image.width == 100 && image.height == 60)
    }

    @Test func hiddenAnnotationsAreNotRendered() throws {
        var document = AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 1)
        document.annotations = [Annotation(shape: .rectangle(CGRect(x: 20, y: 15, width: 120, height: 60)), isHidden: true)]
        let image = try #require(renderer.renderFlattened(document))
        let base = try #require(renderer.renderFlattened(AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 1)))
        #expect(Self.difference(image, base) == 0)
    }

    // MARK: - Snapshot support

    private func assertSnapshot(_ image: CGImage, named name: String, filePath: String = #filePath) throws {
        let directory = URL(fileURLWithPath: filePath).deletingLastPathComponent().appendingPathComponent("__Snapshots__")
        let url = directory.appendingPathComponent("\(name).png")
        let record = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1"
        if record || !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.writePNG(image, to: url)
            return
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let reference = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            Issue.record("Unreadable snapshot \(name)")
            return
        }
        #expect(reference.width == image.width && reference.height == image.height, "\(name): size changed")
        let diff = Self.difference(image, reference)
        if diff > 0.02 {
            let failure = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-actual.png")
            try? Self.writePNG(image, to: failure)
            Issue.record("Snapshot \(name) differs by \(diff * 100)% — actual written to \(failure.path)")
        }
    }

    /// Fraction of pixels whose channels differ by more than 24/255.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 1 }
        let pa = pixels(a), pb = pixels(b)
        var differing = 0
        for index in stride(from: 0, to: pa.count, by: 4) {
            for channel in 0..<4 where abs(Int(pa[index + channel]) - Int(pb[index + channel])) > 24 {
                differing += 1
                break
            }
        }
        return Double(differing) / Double(a.width * a.height)
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        buffer.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return buffer
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
