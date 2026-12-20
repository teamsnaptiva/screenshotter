import CoreGraphics
import Foundation
import Testing

@testable import AnnotationKit

func makeTestImage(width: Int = 200, height: Int = 120) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    // Deterministic pattern: horizontal gradient with a checkerboard so blur and pixelate change pixels visibly.
    for y in 0..<height {
        for x in 0..<width {
            let checker = ((x / 10) + (y / 10)) % 2 == 0
            let value = CGFloat(x) / CGFloat(width)
            ctx.setFillColor(CGColor(srgbRed: value, green: checker ? 0.8 : 0.2, blue: 1 - value, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return ctx.makeImage()!
}

@Suite("Annotation geometry")
struct AnnotationGeometryTests {
    @Test func strokedRectangleHitsOnlyNearEdges() {
        let annotation = Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 100, height: 50)), style: AnnotationStyle(lineWidth: 4))
        #expect(annotation.contains(CGPoint(x: 10, y: 30), tolerance: 2))
        #expect(!annotation.contains(CGPoint(x: 60, y: 35), tolerance: 2))
        var filled = annotation
        filled.style.fill = .fill
        #expect(filled.contains(CGPoint(x: 60, y: 35), tolerance: 2))
    }

    @Test func ellipseHitTesting() {
        let annotation = Annotation(shape: .ellipse(CGRect(x: 0, y: 0, width: 100, height: 100)), style: AnnotationStyle(lineWidth: 4))
        #expect(annotation.contains(CGPoint(x: 50, y: 1), tolerance: 2))
        #expect(!annotation.contains(CGPoint(x: 50, y: 50), tolerance: 2))
        #expect(!annotation.contains(CGPoint(x: 2, y: 2), tolerance: 2))
    }

    @Test func arrowHitTestingIncludesHead() {
        let annotation = Annotation(shape: .arrow(start: .zero, end: CGPoint(x: 100, y: 0), control: nil))
        #expect(annotation.contains(CGPoint(x: 50, y: 2), tolerance: 2))
        #expect(annotation.contains(CGPoint(x: 98, y: 5), tolerance: 2))
        #expect(!annotation.contains(CGPoint(x: 50, y: 30), tolerance: 2))
    }

    @Test func curvedArrowFollowsCurve() {
        let control = Geometry.quadControl(start: .zero, end: CGPoint(x: 100, y: 0), through: CGPoint(x: 50, y: 40))
        let annotation = Annotation(shape: .arrow(start: .zero, end: CGPoint(x: 100, y: 0), control: control))
        #expect(annotation.contains(CGPoint(x: 50, y: 40), tolerance: 3))
        #expect(!annotation.contains(CGPoint(x: 50, y: 0), tolerance: 3))
    }

    @Test func movingTranslatesEveryKind() {
        let delta = CGPoint(x: 5, y: -3)
        let shapes: [AnnotationShape] = [
            .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)),
            .line(start: .zero, end: CGPoint(x: 10, y: 10)),
            .arrow(start: .zero, end: CGPoint(x: 10, y: 0), control: CGPoint(x: 5, y: 5)),
            .freehand([.zero, CGPoint(x: 3, y: 3)]),
            .text(origin: .zero, string: "Hi"),
            .counter(center: .zero, number: 1),
            .stamp(center: .zero, symbol: "👍"),
            .ruler(start: .zero, end: CGPoint(x: 0, y: 10)),
        ]
        for shape in shapes {
            let annotation = Annotation(shape: shape)
            let moved = annotation.moved(by: delta)
            let before = annotation.bounds, after = moved.bounds
            #expect(abs(after.minX - before.minX - delta.x) < 0.001, "\(shape.kind)")
            #expect(abs(after.minY - before.minY - delta.y) < 0.001, "\(shape.kind)")
        }
    }

    @Test func resizingRectangleWithHandles() {
        let annotation = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 50)))
        let resized = annotation.resized(handle: .bottomRight, to: CGPoint(x: 200, y: 80), constrain: false)
        guard case .rectangle(let rect) = resized.shape else { Issue.record("wrong shape"); return }
        #expect(rect == CGRect(x: 0, y: 0, width: 200, height: 80))

        let aspect = annotation.resized(handle: .bottomRight, to: CGPoint(x: 200, y: 60), constrain: true)
        guard case .rectangle(let kept) = aspect.shape else { Issue.record("wrong shape"); return }
        #expect(abs(kept.width / kept.height - 2) < 0.001)
    }

    @Test func resizingFreehandScalesPoints() {
        let annotation = Annotation(shape: .freehand([.zero, CGPoint(x: 10, y: 10)]))
        let resized = annotation.resized(handle: .bottomRight, to: CGPoint(x: 20, y: 20), constrain: false)
        guard case .freehand(let points) = resized.shape else { Issue.record("wrong shape"); return }
        #expect(points.last == CGPoint(x: 20, y: 20))
    }

    @Test func arrowControlHandleCurvesAndStraightens() {
        let annotation = Annotation(shape: .arrow(start: .zero, end: CGPoint(x: 100, y: 0), control: nil))
        let curved = annotation.resized(handle: .control, to: CGPoint(x: 50, y: 30), constrain: false)
        guard case .arrow(_, _, let control) = curved.shape else { Issue.record("wrong shape"); return }
        #expect(control != nil)
        let straight = curved.resized(handle: .control, to: CGPoint(x: 50, y: 1), constrain: false)
        guard case .arrow(_, _, let none) = straight.shape else { Issue.record("wrong shape"); return }
        #expect(none == nil)
    }

    @Test func textResizeChangesFontSize() {
        let annotation = Annotation(shape: .text(origin: .zero, string: "Hello"), style: AnnotationStyle(fontSize: 20))
        let bounds = annotation.bounds
        let bigger = annotation.resized(handle: .bottomRight, to: CGPoint(x: bounds.maxX * 2, y: bounds.maxY * 2), constrain: false)
        #expect(bigger.style.fontSize > 30)
    }

    @Test func handlesMatchKind() {
        #expect(Annotation(shape: .rectangle(.init(x: 0, y: 0, width: 5, height: 5))).handles.count == 8)
        #expect(Annotation(shape: .line(start: .zero, end: CGPoint(x: 1, y: 1))).handles.count == 2)
        #expect(Annotation(shape: .arrow(start: .zero, end: CGPoint(x: 1, y: 1), control: nil)).handles.count == 3)
        #expect(Annotation(shape: .counter(center: .zero, number: 1)).handles.count == 4)
    }

    @Test func annotationsRoundTripThroughJSON() throws {
        let annotations = [
            Annotation(
                shape: .arrow(start: .zero, end: CGPoint(x: 10, y: 5), control: CGPoint(x: 3, y: 9)), style: AnnotationStyle(color: .blue, arrowHead: .double)),
            Annotation(shape: .text(origin: CGPoint(x: 1, y: 2), string: "Merhaba 👋"), style: AnnotationStyle(textBackground: .pill)),
            Annotation(shape: .spotlight(CGRect(x: 1, y: 2, width: 3, height: 4), elliptical: true), isLocked: true),
            Annotation(shape: .counter(center: CGPoint(x: 4, y: 4), number: 3), style: AnnotationStyle(counterShape: .roundedSquare, counterFill: .outlined)),
        ]
        let data = try JSONEncoder().encode(annotations)
        let decoded = try JSONDecoder().decode([Annotation].self, from: data)
        #expect(decoded == annotations)
    }

    @Test func counterLabels() {
        #expect(CounterNumbering.decimal.label(for: 27) == "27")
        #expect([1, 26, 27, 28, 52, 702, 703].map(CounterNumbering.uppercase.label) == ["A", "Z", "AA", "AB", "AZ", "ZZ", "AAA"])
        #expect([1, 26, 27, 28].map(CounterNumbering.lowercase.label) == ["a", "z", "aa", "ab"])
        #expect([1, 4, 9, 40, 90, 400, 900, 1994].map(CounterNumbering.roman.label) == ["I", "IV", "IX", "XL", "XC", "CD", "CM", "MCMXCIV"])
        #expect(CounterNumbering.uppercase.label(for: 0) == "0")
        #expect(CounterNumbering.roman.label(for: 4000) == "4000")
    }

    @Test func counterNumberingSurvivesProjectRoundTrip() throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AnnotationStyle())) as? [String: Any])
        json["counterNumbering"] = "roman"
        let decoded = try JSONDecoder().decode(AnnotationStyle.self, from: JSONSerialization.data(withJSONObject: json))
        let saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        #expect(saved["counterNumbering"] as? String == "roman")
    }

    @Test func stylesSavedBeforeBadgeOptionsDecodeWithDefaults() throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AnnotationStyle(color: .blue, fontSize: 30))) as? [String: Any])
        json.removeValue(forKey: "counterShape")
        json.removeValue(forKey: "counterFill")
        json.removeValue(forKey: "counterNumbering")
        let decoded = try JSONDecoder().decode(AnnotationStyle.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded == AnnotationStyle(color: .blue, fontSize: 30))
        #expect(decoded.counterShape == .circle)
        #expect(decoded.counterFill == .filled)
        #expect(decoded.counterNumbering == .decimal)
    }

    @Test func squareBadgesAreHitInTheirCorners() {
        let center = CGPoint(x: 50, y: 50)
        let radius = TextLayout.counterRadius(for: AnnotationStyle(fontSize: 24))
        let corner = CGPoint(x: center.x + radius * 0.9, y: center.y + radius * 0.9)
        let circle = Annotation(shape: .counter(center: center, number: 1), style: AnnotationStyle(fontSize: 24))
        let square = Annotation(shape: .counter(center: center, number: 1), style: AnnotationStyle(fontSize: 24, counterShape: .square))
        #expect(!circle.contains(corner, tolerance: 0))
        #expect(square.contains(corner, tolerance: 0))
        #expect(!square.contains(CGPoint(x: center.x + radius * 1.5, y: center.y), tolerance: 0))
    }
}

@Suite("Document & history")
struct DocumentTests {
    @Test func documentBoundsUseScale() {
        let document = AnnotationDocument(baseImage: makeTestImage(width: 200, height: 100), scale: 2)
        #expect(document.imageBounds == CGRect(x: 0, y: 0, width: 100, height: 50))
        #expect(document.cropRect == document.imageBounds)
        #expect(document.croppedPixelSize == CGSize(width: 200, height: 100))
    }

    @Test func cropRectIsClampedToImage() {
        let document = AnnotationDocument(baseImage: makeTestImage(width: 100, height: 100), scale: 1, cropRect: CGRect(x: 50, y: 50, width: 500, height: 500))
        #expect(document.cropRect == CGRect(x: 50, y: 50, width: 50, height: 50))
    }

    @Test func croppingTranslatesAnnotations() {
        var document = AnnotationDocument(baseImage: makeTestImage(width: 200, height: 120), scale: 2, cropRect: CGRect(x: 10, y: 10, width: 50, height: 30))
        document.annotations = [Annotation(shape: .counter(center: CGPoint(x: 20, y: 20), number: 1))]
        let cropped = document.croppedToCropRect()
        #expect(cropped.baseImage.width == 100)
        #expect(cropped.baseImage.height == 60)
        #expect(cropped.cropRect == CGRect(x: 0, y: 0, width: 50, height: 30))
        guard case .counter(let center, _) = cropped.annotations[0].shape else { Issue.record("wrong shape"); return }
        #expect(center == CGPoint(x: 10, y: 10))
    }

    @Test func nextCounterNumber() {
        var document = AnnotationDocument(baseImage: makeTestImage(), scale: 1)
        #expect(document.nextCounterNumber == 1)
        document.annotations = [
            Annotation(shape: .counter(center: .zero, number: 1)),
            Annotation(shape: .counter(center: .zero, number: 4)),
        ]
        #expect(document.nextCounterNumber == 5)
    }

    @Test func undoRedo() {
        var history = UndoHistory(limit: 3)
        let a = DocumentState(annotations: [], cropRect: .zero, beautify: .none)
        var b = a
        b.annotations = [Annotation(shape: .counter(center: .zero, number: 1))]
        history.record(a)
        #expect(history.canUndo)
        let restored = history.undo(current: b)
        #expect(restored == a)
        #expect(history.canRedo)
        #expect(history.redo(current: a) == b)
    }

    @Test func historyRespectsLimitAndClearsRedo() {
        var history = UndoHistory(limit: 2)
        for index in 0..<5 {
            history.record(DocumentState(annotations: [], cropRect: CGRect(x: index, y: 0, width: 1, height: 1), beautify: .none))
        }
        #expect(history.undoStack.count == 2)
        _ = history.undo(current: DocumentState(annotations: [], cropRect: .zero, beautify: .none))
        history.record(DocumentState(annotations: [], cropRect: CGRect(x: 9, y: 9, width: 1, height: 1), beautify: .none))
        #expect(!history.canRedo)
    }
}

@Suite("Beautify")
struct BeautifyTests {
    @Test func disabledLayoutIsIdentity() {
        let layout = BeautifyStyle.none.layout(imageSize: CGSize(width: 100, height: 50))
        #expect(layout.canvasSize == CGSize(width: 100, height: 50))
        #expect(layout.imageRect == CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    @Test func paddingAndAspect() {
        var style = BeautifyStyle.none
        style.isEnabled = true
        style.padding = 10
        let layout = style.layout(imageSize: CGSize(width: 100, height: 50))
        #expect(layout.canvasSize == CGSize(width: 120, height: 70))
        #expect(layout.imageRect.origin == CGPoint(x: 10, y: 10))

        style.aspect = .square
        let square = style.layout(imageSize: CGSize(width: 100, height: 50))
        #expect(square.canvasSize.width == square.canvasSize.height)
        #expect(abs(square.imageRect.midX - square.canvasSize.width / 2) <= 0.5)
        #expect(abs(square.imageRect.midY - square.canvasSize.height / 2) <= 0.5)
    }
}
