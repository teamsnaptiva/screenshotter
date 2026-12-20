import AnnotationKit
import ExportKit
import SettingsKit

/// Localized names for model enums.
extension AnnotationTool {
    var title: String {
        switch self {
        case .select: L("Select")
        case .pen: L("Pen")
        case .line: L("Line")
        case .arrow: L("Arrow")
        case .rectangle: L("Rectangle")
        case .ellipse: L("Ellipse")
        case .highlighter: L("Highlighter")
        case .text: L("Text")
        case .counter: L("Step Counter")
        case .blur: L("Blur")
        case .pixelate: L("Pixelate")
        case .spotlight: L("Spotlight")
        case .magnifier: L("Magnifier")
        case .stamp: L("Emoji Stamp")
        case .ruler: L("Ruler")
        }
    }

    /// Tooltip including the single-key shortcut.
    var helpText: String { "\(title) (\(String(keyEquivalent).uppercased()))" }
}

extension AnnotationKind {
    var title: String {
        switch self {
        case .rectangle: L("Rectangle")
        case .ellipse: L("Ellipse")
        case .line: L("Line")
        case .arrow: L("Arrow")
        case .freehand: L("Pen")
        case .highlighter: L("Highlighter")
        case .text: L("Text")
        case .counter: L("Step Counter")
        case .blur: L("Blur")
        case .pixelate: L("Pixelate")
        case .spotlight: L("Spotlight")
        case .magnifier: L("Magnifier")
        case .stamp: L("Emoji Stamp")
        case .image: L("Image")
        case .ruler: L("Ruler")
        }
    }

    var symbolName: String {
        self == .image ? "photo" : AnnotationTool(kind: self).symbolName
    }
}

extension ArrowHeadStyle {
    var title: String {
        switch self {
        case .filled: L("Filled Head")
        case .open: L("Open Head")
        case .double: L("Double Headed")
        case .none: L("No Head")
        }
    }

    var symbolName: String {
        switch self {
        case .filled: "arrow.up.right"
        case .open: "chevron.right"
        case .double: "arrow.left.and.right"
        case .none: "line.diagonal"
        }
    }
}

extension ShapeFillStyle {
    var title: String {
        switch self {
        case .stroke: L("Outline")
        case .fill: L("Filled")
        case .strokeAndTint: L("Outline with Tint")
        }
    }

    var symbolName: String {
        switch self {
        case .stroke: "square"
        case .fill: "square.fill"
        case .strokeAndTint: "square.dashed.inset.filled"
        }
    }
}

extension TextBackgroundStyle {
    var title: String {
        switch self {
        case .plain: L("Plain")
        case .outline: L("Outlined")
        case .pill: L("Background")
        }
    }

    var symbolName: String {
        switch self {
        case .plain: "textformat"
        case .outline: "character.textbox"
        case .pill: "capsule.fill"
        }
    }
}

extension CounterShape {
    var title: String {
        switch self {
        case .circle: L("Circle")
        case .roundedSquare: L("Rounded Square")
        case .square: L("Square")
        }
    }

    var symbolName: String {
        switch self {
        case .circle: "circle"
        case .roundedSquare: "app"
        case .square: "square"
        }
    }
}

extension CounterNumbering {
    var title: String {
        switch self {
        case .decimal: L("Numbers (1, 2, 3)")
        case .uppercase: L("Uppercase (A, B, C)")
        case .lowercase: L("Lowercase (a, b, c)")
        case .roman: L("Roman (I, II, III)")
        }
    }
}

extension CounterFill {
    var title: String {
        switch self {
        case .filled: L("Filled")
        case .outlined: L("Outlined")
        case .numberOnly: L("Number Only")
        }
    }

    /// A numbered SF Symbol that previews this fill in the given badge shape.
    func symbolName(for shape: CounterShape) -> String {
        let base = shape == .circle ? "1.circle" : "1.square"
        switch self {
        case .filled: return base + ".fill"
        case .outlined: return base
        case .numberOnly: return "textformat.123"
        }
    }
}

extension ImageFormat {
    var localizedDescription: String {
        switch self {
        case .png: L("PNG — lossless")
        case .jpeg: L("JPEG — smaller files")
        case .heic: L("HEIC — smallest files")
        case .tiff: L("TIFF — uncompressed")
        case .pdf: L("PDF — document")
        case .webp: L("WebP — small files for the web")
        case .avif: L("AVIF — smallest modern format")
        }
    }
}

extension BeautifyAspect {
    var title: String {
        switch self {
        case .auto: L("Auto")
        case .square: "1:1"
        case .landscape16x9: "16:9"
        case .landscape4x3: "4:3"
        case .portrait9x16: "9:16"
        case .portrait4x5: "4:5"
        }
    }
}
