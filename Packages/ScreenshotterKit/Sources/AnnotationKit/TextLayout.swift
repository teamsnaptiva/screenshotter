import AppKit

/// Text measurement shared by rendering, hit testing and inline editing so all three agree exactly.
public enum TextLayout {
    public static func font(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: max(4, size), weight: .semibold)
        if let rounded = base.fontDescriptor.withDesign(.rounded), let font = NSFont(descriptor: rounded, size: max(4, size)) {
            return font
        }
        return base
    }

    /// Foreground color for text given the background style.
    public static func foregroundColor(for style: AnnotationStyle) -> RGBAColor {
        switch style.textBackground {
        case .pill: style.color.contrastingForeground
        case .plain, .outline: style.color
        }
    }

    public static func attributes(for style: AnnotationStyle) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(size: style.fontSize),
            .foregroundColor: foregroundColor(for: style).withAlpha(style.color.alpha).nsColor,
            .paragraphStyle: paragraph,
        ]
        if style.textBackground == .outline {
            attributes[.strokeColor] = style.color.contrastingForeground.nsColor
            attributes[.strokeWidth] = -4.0
        }
        return attributes
    }

    /// Inner padding between the text and its frame.
    public static func padding(for style: AnnotationStyle) -> CGSize {
        switch style.textBackground {
        case .pill: CGSize(width: (style.fontSize * 0.5).rounded(), height: (style.fontSize * 0.22).rounded())
        case .outline, .plain: CGSize(width: 4, height: 2)
        }
    }

    /// Size of the rendered glyphs (without padding). Empty strings measure as a single space so the caret stays visible.
    public static func textSize(_ string: String, style: AnnotationStyle) -> CGSize {
        let measured = string.isEmpty ? " " : string
        let rect = (measured as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes(for: style)
        )
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    /// The annotation frame for text whose top-left corner sits at `origin`.
    public static func frame(origin: CGPoint, string: String, style: AnnotationStyle) -> CGRect {
        let size = textSize(string, style: style)
        let padding = padding(for: style)
        return CGRect(x: origin.x, y: origin.y, width: size.width + padding.width * 2, height: size.height + padding.height * 2)
    }

    /// Radius of numbered step badges.
    public static func counterRadius(for style: AnnotationStyle) -> CGFloat {
        max(10, style.fontSize * 0.72)
    }

    /// Outline of a step badge centered at `center`, matching its shape setting, shrunk by `inset` on every side.
    public static func counterPath(center: CGPoint, style: AnnotationStyle, inset: CGFloat = 0) -> CGPath {
        let radius = max(0, counterRadius(for: style) - inset)
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        switch style.counterShape {
        case .circle:
            return CGPath(ellipseIn: rect, transform: nil)
        case .roundedSquare:
            return CGPath(roundedRect: rect, cornerWidth: radius * 0.42, cornerHeight: radius * 0.42, transform: nil)
        case .square:
            return CGPath(rect: rect, transform: nil)
        }
    }

    /// Side length of emoji stamps.
    public static func stampSide(for style: AnnotationStyle) -> CGFloat {
        max(16, style.fontSize * 1.8)
    }
}
