import CoreGraphics
import Foundation

/// A draggable control point of a selected annotation.
public enum HandleKind: String, Hashable, Sendable, CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case start, end, control

    /// The handle on the opposite side of a rectangle (used as the anchor while resizing).
    var opposite: HandleKind {
        switch self {
        case .topLeft: .bottomRight
        case .top: .bottom
        case .topRight: .bottomLeft
        case .right: .left
        case .bottomRight: .topLeft
        case .bottom: .top
        case .bottomLeft: .topRight
        case .left: .right
        case .start: .end
        case .end: .start
        case .control: .control
        }
    }

    public static let rectHandles: [HandleKind] = [.topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]
    public static let cornerHandles: [HandleKind] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
}

public struct Handle: Equatable, Sendable {
    public var kind: HandleKind
    public var point: CGPoint

    public init(kind: HandleKind, point: CGPoint) {
        self.kind = kind
        self.point = point
    }
}

public extension CGRect {
    /// Location of a rectangle handle.
    func point(for handle: HandleKind) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: minX, y: minY)
        case .top: CGPoint(x: midX, y: minY)
        case .topRight: CGPoint(x: maxX, y: minY)
        case .right: CGPoint(x: maxX, y: midY)
        case .bottomRight: CGPoint(x: maxX, y: maxY)
        case .bottom: CGPoint(x: midX, y: maxY)
        case .bottomLeft: CGPoint(x: minX, y: maxY)
        case .left: CGPoint(x: minX, y: midY)
        case .start, .end, .control: center
        }
    }

    /// Returns a new rectangle produced by dragging `handle` to `point`.
    /// - Parameter keepAspect: preserves the original aspect ratio for corner handles.
    func resizing(handle: HandleKind, to point: CGPoint, keepAspect: Bool = false) -> CGRect {
        var minX = self.minX, minY = self.minY, maxX = self.maxX, maxY = self.maxY
        switch handle {
        case .topLeft: minX = point.x; minY = point.y
        case .top: minY = point.y
        case .topRight: maxX = point.x; minY = point.y
        case .right: maxX = point.x
        case .bottomRight: maxX = point.x; maxY = point.y
        case .bottom: maxY = point.y
        case .bottomLeft: minX = point.x; maxY = point.y
        case .left: minX = point.x
        case .start, .end, .control: return self
        }
        var result = CGRect(corner: CGPoint(x: minX, y: minY), corner: CGPoint(x: maxX, y: maxY))
        if keepAspect, HandleKind.cornerHandles.contains(handle), width > 0, height > 0 {
            let anchor = self.point(for: handle.opposite)
            let aspect = width / height
            var newWidth = result.width
            var newHeight = result.height
            if newWidth / max(newHeight, .ulpOfOne) > aspect { newHeight = newWidth / aspect } else { newWidth = newHeight * aspect }
            let signX: CGFloat = point.x >= anchor.x ? 1 : -1
            let signY: CGFloat = point.y >= anchor.y ? 1 : -1
            result = CGRect(corner: anchor, corner: CGPoint(x: anchor.x + signX * newWidth, y: anchor.y + signY * newHeight))
        }
        return result
    }
}

public extension Annotation {
    /// Visual bounds including stroke width, arrow heads and shadows' core area.
    var bounds: CGRect {
        let pad = style.lineWidth / 2 + 1
        switch shape {
        case .rectangle(let rect), .ellipse(let rect):
            return rect.insetBy(dx: -pad, dy: -pad)
        case .blur(let rect), .pixelate(let rect), .spotlight(let rect, _), .image(let rect, _):
            return rect
        case .magnifier(let rect):
            return rect.insetBy(dx: -pad, dy: -pad)
        case .line(let start, let end), .ruler(let start, let end):
            let extra: CGFloat = kind == .ruler ? max(style.lineWidth * 3, 14) : pad
            return CGRect(corner: start, corner: end).insetBy(dx: -extra, dy: -extra)
        case .arrow(let start, let end, let control):
            let points = control.map { Geometry.sampleQuad(start, $0, end) } ?? [start, end]
            let head = ArrowGeometry.headLength(lineWidth: style.lineWidth)
            return Geometry.boundingRect(of: points).insetBy(dx: -head, dy: -head)
        case .freehand(let points):
            return Geometry.boundingRect(of: points).insetBy(dx: -pad, dy: -pad)
        case .highlighter(let points):
            let width = HighlighterGeometry.width(for: style) / 2 + 1
            return Geometry.boundingRect(of: points).insetBy(dx: -width, dy: -width)
        case .text(let origin, let string):
            return TextLayout.frame(origin: origin, string: string, style: style)
        case .counter(let center, _):
            let radius = TextLayout.counterRadius(for: style)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        case .stamp(let center, _):
            let side = TextLayout.stampSide(for: style)
            return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        }
    }

    /// Whether `point` hits the annotation, using `tolerance` points of slack around thin strokes.
    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let strokeSlack = style.lineWidth / 2 + tolerance
        switch shape {
        case .rectangle(let rect):
            if style.fill != .stroke { return rect.insetBy(dx: -strokeSlack, dy: -strokeSlack).contains(point) }
            let outer = rect.insetBy(dx: -strokeSlack, dy: -strokeSlack)
            let inner = rect.insetBy(dx: strokeSlack, dy: strokeSlack)
            return outer.contains(point) && (inner.isNull || inner.isEmpty || !inner.contains(point))
        case .ellipse(let rect):
            let outer = rect.insetBy(dx: -strokeSlack, dy: -strokeSlack)
            guard ellipseContains(outer, point) else { return false }
            if style.fill != .stroke { return true }
            let inner = rect.insetBy(dx: strokeSlack, dy: strokeSlack)
            return inner.width <= 0 || inner.height <= 0 || !ellipseContains(inner, point)
        case .blur(let rect), .pixelate(let rect), .image(let rect, _):
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .spotlight(let rect, let elliptical):
            return elliptical
                ? ellipseContains(rect.insetBy(dx: -tolerance, dy: -tolerance), point) : rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .magnifier(let rect):
            return ellipseContains(rect.insetBy(dx: -strokeSlack, dy: -strokeSlack), point)
        case .line(let start, let end), .ruler(let start, let end):
            return Geometry.distance(from: point, toSegment: start, end) <= strokeSlack + (kind == .ruler ? 4 : 0)
        case .arrow(let start, let end, let control):
            let points = control.map { Geometry.sampleQuad(start, $0, end) } ?? [start, end]
            let headSlack = ArrowGeometry.headWidth(lineWidth: style.lineWidth) / 2
            if point.distance(to: end) <= headSlack + tolerance { return true }
            return Geometry.distance(from: point, toPolyline: points) <= strokeSlack
        case .freehand(let points):
            return Geometry.distance(from: point, toPolyline: points) <= strokeSlack
        case .highlighter(let points):
            return Geometry.distance(from: point, toPolyline: points) <= HighlighterGeometry.width(for: style) / 2 + tolerance
        case .text, .stamp:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .counter(let center, _):
            if style.counterShape == .circle {
                return point.distance(to: center) <= TextLayout.counterRadius(for: style) + tolerance
            }
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    /// Handles shown when the annotation is selected.
    var handles: [Handle] {
        switch shape {
        case .rectangle(let rect), .ellipse(let rect), .blur(let rect), .pixelate(let rect),
            .spotlight(let rect, _), .magnifier(let rect), .image(let rect, _):
            return HandleKind.rectHandles.map { Handle(kind: $0, point: rect.point(for: $0)) }
        case .freehand(let points), .highlighter(let points):
            let rect = Geometry.boundingRect(of: points)
            return HandleKind.rectHandles.map { Handle(kind: $0, point: rect.point(for: $0)) }
        case .line(let start, let end), .ruler(let start, let end):
            return [Handle(kind: .start, point: start), Handle(kind: .end, point: end)]
        case .arrow(let start, let end, let control):
            let mid = control.map { Geometry.quadPoint(start, $0, end, t: 0.5) } ?? CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            return [Handle(kind: .start, point: start), Handle(kind: .end, point: end), Handle(kind: .control, point: mid)]
        case .text, .counter, .stamp:
            let rect = bounds
            return HandleKind.cornerHandles.map { Handle(kind: $0, point: rect.point(for: $0)) }
        }
    }

    /// Returns a copy translated by `delta`.
    func moved(by delta: CGPoint) -> Annotation {
        var copy = self
        switch shape {
        case .rectangle(let rect): copy.shape = .rectangle(rect.offsetBy(dx: delta.x, dy: delta.y))
        case .ellipse(let rect): copy.shape = .ellipse(rect.offsetBy(dx: delta.x, dy: delta.y))
        case .blur(let rect): copy.shape = .blur(rect.offsetBy(dx: delta.x, dy: delta.y))
        case .pixelate(let rect): copy.shape = .pixelate(rect.offsetBy(dx: delta.x, dy: delta.y))
        case .spotlight(let rect, let elliptical): copy.shape = .spotlight(rect.offsetBy(dx: delta.x, dy: delta.y), elliptical: elliptical)
        case .magnifier(let rect): copy.shape = .magnifier(rect.offsetBy(dx: delta.x, dy: delta.y))
        case .image(let rect, let id): copy.shape = .image(rect.offsetBy(dx: delta.x, dy: delta.y), assetID: id)
        case .line(let start, let end): copy.shape = .line(start: start + delta, end: end + delta)
        case .ruler(let start, let end): copy.shape = .ruler(start: start + delta, end: end + delta)
        case .arrow(let start, let end, let control): copy.shape = .arrow(start: start + delta, end: end + delta, control: control.map { $0 + delta })
        case .freehand(let points): copy.shape = .freehand(points.map { $0 + delta })
        case .highlighter(let points): copy.shape = .highlighter(points.map { $0 + delta })
        case .text(let origin, let string): copy.shape = .text(origin: origin + delta, string: string)
        case .counter(let center, let number): copy.shape = .counter(center: center + delta, number: number)
        case .stamp(let center, let symbol): copy.shape = .stamp(center: center + delta, symbol: symbol)
        }
        return copy
    }

    /// Returns a copy with `handle` dragged to `point`.
    /// - Parameter constrain: keeps aspect ratio for rect-like shapes and snaps angles for line-like shapes.
    func resized(handle: HandleKind, to point: CGPoint, constrain: Bool) -> Annotation {
        var copy = self
        switch shape {
        case .rectangle(let rect): copy.shape = .rectangle(rect.resizing(handle: handle, to: point, keepAspect: constrain))
        case .ellipse(let rect): copy.shape = .ellipse(rect.resizing(handle: handle, to: point, keepAspect: constrain))
        case .blur(let rect): copy.shape = .blur(rect.resizing(handle: handle, to: point, keepAspect: constrain))
        case .pixelate(let rect): copy.shape = .pixelate(rect.resizing(handle: handle, to: point, keepAspect: constrain))
        case .spotlight(let rect, let elliptical):
            copy.shape = .spotlight(rect.resizing(handle: handle, to: point, keepAspect: constrain), elliptical: elliptical)
        case .magnifier(let rect): copy.shape = .magnifier(rect.resizing(handle: handle, to: point, keepAspect: true))
        case .image(let rect, let id): copy.shape = .image(rect.resizing(handle: handle, to: point, keepAspect: !constrain), assetID: id)
        case .freehand(let points):
            copy.shape = .freehand(Self.remap(points, handle: handle, to: point, keepAspect: constrain))
        case .highlighter(let points):
            copy.shape = .highlighter(Self.remap(points, handle: handle, to: point, keepAspect: constrain))
        case .line(let start, let end):
            switch handle {
            case .start: copy.shape = .line(start: constrain ? Geometry.constrainAngle(from: end, to: point) : point, end: end)
            case .end: copy.shape = .line(start: start, end: constrain ? Geometry.constrainAngle(from: start, to: point) : point)
            default: break
            }
        case .ruler(let start, let end):
            switch handle {
            case .start: copy.shape = .ruler(start: constrain ? Geometry.constrainAngle(from: end, to: point) : point, end: end)
            case .end: copy.shape = .ruler(start: start, end: constrain ? Geometry.constrainAngle(from: start, to: point) : point)
            default: break
            }
        case .arrow(let start, let end, let control):
            switch handle {
            case .start:
                let newStart = constrain ? Geometry.constrainAngle(from: end, to: point) : point
                copy.shape = .arrow(start: newStart, end: end, control: control)
            case .end:
                let newEnd = constrain ? Geometry.constrainAngle(from: start, to: point) : point
                copy.shape = .arrow(start: start, end: newEnd, control: control)
            case .control:
                let straightMid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                if constrain || Geometry.distance(from: point, toSegment: start, end) < 4 || point.distance(to: straightMid) < 4 {
                    copy.shape = .arrow(start: start, end: end, control: nil)
                } else {
                    copy.shape = .arrow(start: start, end: end, control: Geometry.quadControl(start: start, end: end, through: point))
                }
            default: break
            }
        case .text(let origin, let string):
            let oldRect = bounds
            let newSize = Self.scaledFontSize(style.fontSize, rect: oldRect, handle: handle, to: point)
            copy.style.fontSize = newSize
            let newFrame = TextLayout.frame(origin: origin, string: string, style: copy.style)
            copy.shape = .text(origin: Self.anchoredOrigin(old: oldRect, newSize: newFrame.size, handle: handle), string: string)
        case .counter(let center, let number):
            copy.style.fontSize = Self.scaledFontSize(style.fontSize, rect: bounds, handle: handle, to: point)
            copy.shape = .counter(center: center, number: number)
        case .stamp(let center, let symbol):
            copy.style.fontSize = Self.scaledFontSize(style.fontSize, rect: bounds, handle: handle, to: point)
            copy.shape = .stamp(center: center, symbol: symbol)
        }
        return copy
    }

    private static func remap(_ points: [CGPoint], handle: HandleKind, to point: CGPoint, keepAspect: Bool) -> [CGPoint] {
        let old = Geometry.boundingRect(of: points)
        let new = old.resizing(handle: handle, to: point, keepAspect: keepAspect)
        // Resizing a degenerate (perfectly straight) stroke along its zero dimension is meaningless; keep it.
        guard old.width > .ulpOfOne || old.height > .ulpOfOne else { return points }
        let source = CGRect(x: old.minX, y: old.minY, width: max(old.width, .ulpOfOne), height: max(old.height, .ulpOfOne))
        return points.map { Geometry.map($0, from: source, to: new) }
    }

    private static func scaledFontSize(_ size: CGFloat, rect: CGRect, handle: HandleKind, to point: CGPoint) -> CGFloat {
        let anchor = rect.point(for: handle.opposite)
        let oldHeight = max(rect.height, 1)
        let newHeight = max(abs(point.y - anchor.y), 4)
        return min(400, max(8, (size * newHeight / oldHeight).rounded()))
    }

    private static func anchoredOrigin(old: CGRect, newSize: CGSize, handle: HandleKind) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: old.maxX - newSize.width, y: old.maxY - newSize.height)
        case .topRight: CGPoint(x: old.minX, y: old.maxY - newSize.height)
        case .bottomLeft: CGPoint(x: old.maxX - newSize.width, y: old.minY)
        default: old.origin
        }
    }

    private func ellipseContains(_ rect: CGRect, _ point: CGPoint) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let rx = rect.width / 2, ry = rect.height / 2
        let dx = (point.x - rect.midX) / rx, dy = (point.y - rect.midY) / ry
        return dx * dx + dy * dy <= 1
    }
}

/// Arrow head proportions shared by geometry and rendering.
public enum ArrowGeometry {
    public static func headLength(lineWidth: CGFloat) -> CGFloat { max(12, lineWidth * 4.2) }
    public static func headWidth(lineWidth: CGFloat) -> CGFloat { max(10, lineWidth * 3.6) }
}

/// Highlighter proportions shared by geometry and rendering.
public enum HighlighterGeometry {
    public static func width(for style: AnnotationStyle) -> CGFloat { max(8, style.lineWidth * 4) }
}
