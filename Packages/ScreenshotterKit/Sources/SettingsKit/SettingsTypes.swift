import AnnotationKit
import CoreGraphics
import ExportKit
import Foundation

/// Annotation tools available in toolbars.
public enum AnnotationTool: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable, Identifiable {
    case select, pen, line, arrow, rectangle, ellipse, highlighter, text, counter
    case blur, pixelate, spotlight, magnifier, stamp, ruler

    public var id: String { rawValue }

    /// SF Symbol name used for the tool's button.
    public var symbolName: String {
        switch self {
        case .select: "cursorarrow"
        case .pen: "scribble"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .blur: "drop.halffull"
        case .pixelate: "squareshape.split.3x3"
        case .spotlight: "flashlight.on.fill"
        case .magnifier: "plus.magnifyingglass"
        case .stamp: "face.smiling"
        case .ruler: "ruler"
        }
    }

    /// Single-key shortcut used while annotating.
    public var keyEquivalent: Character {
        switch self {
        case .select: "v"
        case .pen: "p"
        case .line: "l"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "o"
        case .highlighter: "h"
        case .text: "t"
        case .counter: "n"
        case .blur: "b"
        case .pixelate: "x"
        case .spotlight: "s"
        case .magnifier: "m"
        case .stamp: "e"
        case .ruler: "u"
        }
    }

    /// Default style for newly created annotations of this tool.
    public var defaultStyle: AnnotationStyle {
        switch self {
        case .select, .pen, .line, .arrow, .rectangle, .ellipse:
            AnnotationStyle(color: .red, lineWidth: 4)
        case .highlighter:
            AnnotationStyle(color: .yellow, lineWidth: 5, shadow: false)
        case .text:
            AnnotationStyle(color: .red, lineWidth: 4, fontSize: 24, textBackground: .plain)
        case .counter:
            AnnotationStyle(color: .red, lineWidth: 4, fontSize: 20)
        case .blur:
            AnnotationStyle(color: .black, lineWidth: 0, shadow: false, intensity: 12)
        case .pixelate:
            AnnotationStyle(color: .black, lineWidth: 0, shadow: false, intensity: 10)
        case .spotlight:
            AnnotationStyle(color: .black, lineWidth: 0, cornerRadius: 10, shadow: false)
        case .magnifier:
            AnnotationStyle(color: .white, lineWidth: 4, intensity: 12)
        case .stamp:
            AnnotationStyle(color: .red, lineWidth: 4, fontSize: 24)
        case .ruler:
            AnnotationStyle(color: .blue, lineWidth: 3, fontSize: 22)
        }
    }

    /// Which style controls the tool exposes.
    public var styleCapabilities: StyleCapabilities {
        switch self {
        case .select: []
        case .pen: [.color, .lineWidth, .opacity, .shadow]
        case .line: [.color, .lineWidth, .opacity, .shadow]
        case .arrow: [.color, .lineWidth, .opacity, .shadow, .arrowHead]
        case .rectangle: [.color, .lineWidth, .opacity, .shadow, .fill, .cornerRadius]
        case .ellipse: [.color, .lineWidth, .opacity, .shadow, .fill]
        case .highlighter: [.color, .lineWidth]
        case .text: [.color, .fontSize, .opacity, .shadow, .textBackground]
        case .counter: [.color, .fontSize, .shadow, .counterStyle]
        case .blur, .pixelate: [.intensity]
        case .spotlight: [.cornerRadius, .opacity]
        case .magnifier: [.color, .lineWidth, .intensity]
        case .stamp: [.fontSize, .shadow, .stampSymbol]
        case .ruler: [.color, .lineWidth]
        }
    }

    /// The tool that edits annotations of `kind`.
    public init(kind: AnnotationKind) {
        switch kind {
        case .rectangle: self = .rectangle
        case .ellipse: self = .ellipse
        case .line: self = .line
        case .arrow: self = .arrow
        case .freehand: self = .pen
        case .highlighter: self = .highlighter
        case .text: self = .text
        case .counter: self = .counter
        case .blur: self = .blur
        case .pixelate: self = .pixelate
        case .spotlight: self = .spotlight
        case .magnifier: self = .magnifier
        case .stamp: self = .stamp
        case .image: self = .select
        case .ruler: self = .ruler
        }
    }

    /// Tools shown by default, in order.
    public static let defaultToolbar: [AnnotationTool] = [
        .select, .arrow, .rectangle, .ellipse, .line, .pen, .highlighter, .text, .counter, .blur, .pixelate, .spotlight, .magnifier, .stamp, .ruler,
    ]
}

/// Style controls a tool supports.
public struct StyleCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let color = StyleCapabilities(rawValue: 1 << 0)
    public static let lineWidth = StyleCapabilities(rawValue: 1 << 1)
    public static let opacity = StyleCapabilities(rawValue: 1 << 2)
    public static let shadow = StyleCapabilities(rawValue: 1 << 3)
    public static let fill = StyleCapabilities(rawValue: 1 << 4)
    public static let cornerRadius = StyleCapabilities(rawValue: 1 << 5)
    public static let arrowHead = StyleCapabilities(rawValue: 1 << 6)
    public static let fontSize = StyleCapabilities(rawValue: 1 << 7)
    public static let textBackground = StyleCapabilities(rawValue: 1 << 8)
    public static let intensity = StyleCapabilities(rawValue: 1 << 9)
    public static let stampSymbol = StyleCapabilities(rawValue: 1 << 10)
    public static let counterStyle = StyleCapabilities(rawValue: 1 << 11)
}

/// A toolbar slot: a tool and whether it is shown.
public struct ToolbarEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var tool: AnnotationTool
    public var isVisible: Bool
    public var id: String { tool.rawValue }

    public init(tool: AnnotationTool, isVisible: Bool = true) {
        self.tool = tool
        self.isVisible = isVisible
    }
}

/// What happens automatically after a capture that does not show the annotation overlay
/// (fullscreen, window, scrolling, repeated region, URL-scheme captures).
public enum PostCaptureAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case copy
    case save
    case openEditor
    case pin

    public var id: String { rawValue }
}

/// What ⏎ does in the capture overlay.
public enum OverlayEnterAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case copy
    case save
    case copyAndSave
    case openEditor
    case pin

    public var id: String { rawValue }
}

public enum AppearanceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }
}

public enum QuickAccessPosition: String, Codable, CaseIterable, Sendable, Identifiable {
    case bottomLeft, bottomRight
    public var id: String { rawValue }
}

public enum ToolbarSize: String, Codable, CaseIterable, Sendable, Identifiable {
    case compact, regular
    public var id: String { rawValue }

    public var buttonSize: CGFloat { self == .compact ? 26 : 32 }
    public var iconSize: CGFloat { self == .compact ? 13 : 15 }
}

public enum MenuBarIconStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case viewfinder, camera, crop, scissors
    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .viewfinder: "camera.viewfinder"
        case .camera: "camera.fill"
        case .crop: "crop"
        case .scissors: "scissors"
        }
    }
}

/// The last captured region, used by "Repeat Last Capture".
public struct SavedRegion: Codable, Equatable, Sendable {
    public var displayID: UInt32
    /// Screen-local rect in points.
    public var rect: CGRect

    public init(displayID: UInt32, rect: CGRect) {
        self.displayID = displayID
        self.rect = rect
    }
}
