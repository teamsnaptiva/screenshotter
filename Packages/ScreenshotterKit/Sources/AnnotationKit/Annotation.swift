import CoreGraphics
import Foundation

/// How arrows terminate.
public enum ArrowHeadStyle: String, Codable, CaseIterable, Sendable {
    case filled
    case open
    case double
    case none
}

/// How shapes are painted.
public enum ShapeFillStyle: String, Codable, CaseIterable, Sendable {
    case stroke
    case fill
    case strokeAndTint
}

/// Decoration applied behind or around text.
public enum TextBackgroundStyle: String, Codable, CaseIterable, Sendable {
    case plain
    case outline
    case pill
}

/// Outline of a numbered step badge.
public enum CounterShape: String, Codable, CaseIterable, Sendable {
    case circle
    case roundedSquare
    case square
}

/// How a numbered step badge is painted.
public enum CounterFill: String, Codable, CaseIterable, Sendable {
    /// Solid badge in the annotation color with a contrasting number.
    case filled
    /// Contrasting badge with a border and number in the annotation color.
    case outlined
    /// The number alone, in the annotation color with a contrasting edge.
    case numberOnly
}

/// The label is derived from the step number, so changing this style never changes the sequence.
public enum CounterNumbering: String, Codable, CaseIterable, Sendable {
    case decimal
    case uppercase
    case lowercase
    case roman

    public func label(for number: Int) -> String {
        guard number > 0 else { return String(number) }
        var value = number
        switch self {
        case .decimal:
            return String(number)
        case .uppercase, .lowercase:
            let first = UInt8(ascii: self == .uppercase ? "A" : "a")
            var letters: [UInt8] = []
            while value > 0 {
                value -= 1  // Spreadsheet columns are one-based at every position.
                letters.append(first + UInt8(value % 26))
                value /= 26
            }
            return String(decoding: letters.reversed(), as: UTF8.self)
        case .roman:
            // Larger values need extended notation. Keep the original number readable instead.
            guard number <= 3999 else { return String(number) }
            var result = ""
            for (amount, symbol) in Self.romanDigits {
                while value >= amount {
                    result += symbol
                    value -= amount
                }
            }
            return result
        }
    }

    private static let romanDigits = [
        (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"),
        (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
    ]
}

/// Visual attributes shared by all annotation kinds. Each kind reads only the fields relevant to it.
public struct AnnotationStyle: Codable, Equatable, Sendable {
    public var color: RGBAColor
    public var lineWidth: CGFloat
    public var opacity: Double
    public var fill: ShapeFillStyle
    public var cornerRadius: CGFloat
    public var arrowHead: ArrowHeadStyle
    public var fontSize: CGFloat
    public var textBackground: TextBackgroundStyle
    public var shadow: Bool
    /// Blur radius / pixel block size / magnification, depending on the kind.
    public var intensity: CGFloat
    public var counterShape: CounterShape
    public var counterFill: CounterFill
    public var counterNumbering: CounterNumbering

    public init(
        color: RGBAColor = .red,
        lineWidth: CGFloat = 4,
        opacity: Double = 1,
        fill: ShapeFillStyle = .stroke,
        cornerRadius: CGFloat = 6,
        arrowHead: ArrowHeadStyle = .filled,
        fontSize: CGFloat = 22,
        textBackground: TextBackgroundStyle = .plain,
        shadow: Bool = true,
        intensity: CGFloat = 12,
        counterShape: CounterShape = .circle,
        counterFill: CounterFill = .filled,
        counterNumbering: CounterNumbering = .decimal
    ) {
        self.color = color
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.fill = fill
        self.cornerRadius = cornerRadius
        self.arrowHead = arrowHead
        self.fontSize = fontSize
        self.textBackground = textBackground
        self.shadow = shadow
        self.intensity = intensity
        self.counterShape = counterShape
        self.counterFill = counterFill
        self.counterNumbering = counterNumbering
    }

    /// Decodes styles saved before newer fields existed, filling those fields with their defaults.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        color = try container.decode(RGBAColor.self, forKey: .color)
        lineWidth = try container.decode(CGFloat.self, forKey: .lineWidth)
        opacity = try container.decode(Double.self, forKey: .opacity)
        fill = try container.decode(ShapeFillStyle.self, forKey: .fill)
        cornerRadius = try container.decode(CGFloat.self, forKey: .cornerRadius)
        arrowHead = try container.decode(ArrowHeadStyle.self, forKey: .arrowHead)
        fontSize = try container.decode(CGFloat.self, forKey: .fontSize)
        textBackground = try container.decode(TextBackgroundStyle.self, forKey: .textBackground)
        shadow = try container.decode(Bool.self, forKey: .shadow)
        intensity = try container.decode(CGFloat.self, forKey: .intensity)
        counterShape = try container.decodeIfPresent(CounterShape.self, forKey: .counterShape) ?? .circle
        counterFill = try container.decodeIfPresent(CounterFill.self, forKey: .counterFill) ?? .filled
        counterNumbering = try container.decodeIfPresent(CounterNumbering.self, forKey: .counterNumbering) ?? .decimal
    }

    public static let `default` = AnnotationStyle()
}

/// Geometry of an annotation in document coordinates (points, origin top-left, y down).
public enum AnnotationShape: Codable, Equatable, Sendable {
    case rectangle(CGRect)
    case ellipse(CGRect)
    case line(start: CGPoint, end: CGPoint)
    case arrow(start: CGPoint, end: CGPoint, control: CGPoint?)
    case freehand([CGPoint])
    case highlighter([CGPoint])
    case text(origin: CGPoint, string: String)
    case counter(center: CGPoint, number: Int)
    case blur(CGRect)
    case pixelate(CGRect)
    case spotlight(CGRect, elliptical: Bool)
    case magnifier(CGRect)
    case stamp(center: CGPoint, symbol: String)
    case image(CGRect, assetID: UUID)
    case ruler(start: CGPoint, end: CGPoint)
}

/// The kind of an annotation, independent of its geometry.
public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case rectangle, ellipse, line, arrow, freehand, highlighter, text, counter
    case blur, pixelate, spotlight, magnifier, stamp, image, ruler
}

public extension AnnotationShape {
    var kind: AnnotationKind {
        switch self {
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .line: .line
        case .arrow: .arrow
        case .freehand: .freehand
        case .highlighter: .highlighter
        case .text: .text
        case .counter: .counter
        case .blur: .blur
        case .pixelate: .pixelate
        case .spotlight: .spotlight
        case .magnifier: .magnifier
        case .stamp: .stamp
        case .image: .image
        case .ruler: .ruler
        }
    }

    /// True for kinds that are defined by a rectangle and resize with eight handles.
    var isRectBased: Bool {
        switch self {
        case .rectangle, .ellipse, .blur, .pixelate, .spotlight, .magnifier, .image: true
        default: false
        }
    }

    /// True for kinds that obscure image content (used to keep them painted beneath other annotations).
    var isRedaction: Bool {
        switch self {
        case .blur, .pixelate: true
        default: false
        }
    }
}

/// A single editable annotation.
public struct Annotation: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var shape: AnnotationShape
    public var style: AnnotationStyle
    public var isLocked: Bool
    public var isHidden: Bool

    public init(
        id: UUID = UUID(),
        shape: AnnotationShape,
        style: AnnotationStyle = .default,
        isLocked: Bool = false,
        isHidden: Bool = false
    ) {
        self.id = id
        self.shape = shape
        self.style = style
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    public var kind: AnnotationKind { shape.kind }
}
