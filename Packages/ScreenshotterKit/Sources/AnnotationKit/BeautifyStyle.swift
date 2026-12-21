import CoreGraphics
import Foundation

/// Background fill used by the beautifier.
public enum BeautifyBackground: Codable, Equatable, Sendable {
    case solid(RGBAColor)
    /// Linear gradient from `start` to `end`; `angle` in degrees (0 = left → right, 90 = top → bottom).
    case gradient(start: RGBAColor, end: RGBAColor, angle: Double)
    case transparent
    /// A built-in mesh-gradient wallpaper (`Wallpaper.id`).
    case wallpaper(String)
}

/// Output aspect ratio for beautified images.
public enum BeautifyAspect: String, Codable, CaseIterable, Sendable {
    case auto
    case square
    case landscape16x9
    case landscape4x3
    case portrait9x16
    case portrait4x5

    /// Width ÷ height, or nil for `.auto`.
    public var ratio: CGFloat? {
        switch self {
        case .auto: nil
        case .square: 1
        case .landscape16x9: 16.0 / 9.0
        case .landscape4x3: 4.0 / 3.0
        case .portrait9x16: 9.0 / 16.0
        case .portrait4x5: 4.0 / 5.0
        }
    }
}

/// Presentation styling that frames a screenshot on a background ("beautified" shots).
public struct BeautifyStyle: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var background: BeautifyBackground
    /// Padding around the image in points.
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    /// Shadow blur radius in points; 0 disables the shadow.
    public var shadowRadius: CGFloat
    public var shadowOpacity: Double
    public var aspect: BeautifyAspect

    public init(
        isEnabled: Bool,
        background: BeautifyBackground,
        padding: CGFloat,
        cornerRadius: CGFloat,
        shadowRadius: CGFloat,
        shadowOpacity: Double,
        aspect: BeautifyAspect
    ) {
        self.isEnabled = isEnabled
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadowRadius = shadowRadius
        self.shadowOpacity = shadowOpacity
        self.aspect = aspect
    }

    public static let none = BeautifyStyle(
        isEnabled: false,
        background: BeautifyPreset.all[0].background,
        padding: 64,
        cornerRadius: 12,
        shadowRadius: 24,
        shadowOpacity: 0.35,
        aspect: .auto
    )

    /// Layout of the beautified output for an image of `imageSize` points.
    public func layout(imageSize: CGSize) -> BeautifyLayout {
        guard isEnabled else {
            return BeautifyLayout(canvasSize: imageSize, imageRect: CGRect(origin: .zero, size: imageSize))
        }
        var canvas = CGSize(width: imageSize.width + padding * 2, height: imageSize.height + padding * 2)
        if let ratio = aspect.ratio {
            if canvas.width / canvas.height > ratio {
                canvas.height = canvas.width / ratio
            } else {
                canvas.width = canvas.height * ratio
            }
        }
        canvas = CGSize(width: canvas.width.rounded(.up), height: canvas.height.rounded(.up))
        let origin = CGPoint(x: ((canvas.width - imageSize.width) / 2).rounded(), y: ((canvas.height - imageSize.height) / 2).rounded())
        return BeautifyLayout(canvasSize: canvas, imageRect: CGRect(origin: origin, size: imageSize))
    }
}

/// Resolved geometry for a beautified render.
public struct BeautifyLayout: Equatable, Sendable {
    public var canvasSize: CGSize
    /// Where the (cropped) screenshot sits inside the canvas.
    public var imageRect: CGRect
}

/// A named background preset.
public struct BeautifyPreset: Identifiable, Sendable {
    public var id: String
    public var background: BeautifyBackground

    public static let all: [BeautifyPreset] =
        [
            BeautifyPreset(id: "sunset", background: .gradient(start: RGBAColor(hex: "#FF7E5F")!, end: RGBAColor(hex: "#FEB47B")!, angle: 45)),
            BeautifyPreset(id: "ocean", background: .gradient(start: RGBAColor(hex: "#2193B0")!, end: RGBAColor(hex: "#6DD5ED")!, angle: 45)),
            BeautifyPreset(id: "grape", background: .gradient(start: RGBAColor(hex: "#8E2DE2")!, end: RGBAColor(hex: "#4A00E0")!, angle: 45)),
            BeautifyPreset(id: "mint", background: .gradient(start: RGBAColor(hex: "#11998E")!, end: RGBAColor(hex: "#38EF7D")!, angle: 45)),
            BeautifyPreset(id: "peach", background: .gradient(start: RGBAColor(hex: "#ED4264")!, end: RGBAColor(hex: "#FFEDBC")!, angle: 45)),
            BeautifyPreset(id: "midnight", background: .gradient(start: RGBAColor(hex: "#232526")!, end: RGBAColor(hex: "#414345")!, angle: 90)),
            BeautifyPreset(id: "sky", background: .gradient(start: RGBAColor(hex: "#A1C4FD")!, end: RGBAColor(hex: "#C2E9FB")!, angle: 90)),
            BeautifyPreset(id: "candy", background: .gradient(start: RGBAColor(hex: "#F857A6")!, end: RGBAColor(hex: "#FF5858")!, angle: 45)),
            BeautifyPreset(id: "aurora", background: .gradient(start: RGBAColor(hex: "#00C9FF")!, end: RGBAColor(hex: "#92FE9D")!, angle: 135)),
            BeautifyPreset(id: "graphite", background: .solid(RGBAColor(hex: "#1C1C1E")!)),
            BeautifyPreset(id: "paper", background: .solid(RGBAColor(hex: "#F2F2F7")!)),
            BeautifyPreset(id: "clear", background: .transparent),
        ] + Wallpaper.all.map { BeautifyPreset(id: "wallpaper-\($0.id)", background: .wallpaper($0.id)) }
}
