import AppKit
import CaptureKit

/// Pixel-precise magnifier shown next to the cursor while selecting.
@MainActor
final class LoupeView: NSView {
    static let pixelRadius = 7
    static let cellSize: CGFloat = 8
    static var gridSide: CGFloat { CGFloat(pixelRadius * 2 + 1) * cellSize }
    static var size: CGSize { CGSize(width: gridSide, height: gridSide + 38) }

    private var neighborhood: CGImage?
    private(set) var color: SampledColor?
    private var pointLabel = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Updates the loupe for `pixel` (top-left pixel coordinates) of `image`.
    func update(image: CGImage, pixel: CGPoint, pointLocation: CGPoint) {
        neighborhood = PixelSampler.neighborhood(of: image, aroundPixel: pixel, radius: Self.pixelRadius)
        color = PixelSampler.color(in: image, atPixel: pixel)
        pointLabel = "\(Int(pointLocation.x.rounded(.down))), \(Int(pointLocation.y.rounded(.down)))"
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = Self.gridSide
        let gridRect = CGRect(x: 0, y: 0, width: side, height: side)
        let radius: CGFloat = 10

        // Card background.
        let card = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(card)
        ctx.setFillColor(NSColor(white: 0.1, alpha: 0.92).cgColor)
        ctx.fillPath()

        // Magnified pixels, clipped to the top rounded area.
        ctx.saveGState()
        let topPath = CGMutablePath()
        topPath.addRoundedRect(in: gridRect, cornerWidth: radius, cornerHeight: radius)
        topPath.addRect(CGRect(x: 0, y: side - radius, width: side, height: radius))
        ctx.addPath(topPath)
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(gridRect)
        if let neighborhood {
            ctx.interpolationQuality = .none
            ctx.saveGState()
            ctx.translateBy(x: 0, y: side)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(neighborhood, in: CGRect(x: 0, y: 0, width: side, height: side))
            ctx.restoreGState()
        }
        // Grid.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(0.5)
        var offset: CGFloat = 0
        while offset <= side {
            ctx.move(to: CGPoint(x: offset, y: 0)); ctx.addLine(to: CGPoint(x: offset, y: side))
            ctx.move(to: CGPoint(x: 0, y: offset)); ctx.addLine(to: CGPoint(x: side, y: offset))
            offset += Self.cellSize
        }
        ctx.strokePath()
        // Crosshair band and center pixel.
        let center = CGFloat(Self.pixelRadius) * Self.cellSize
        ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor)
        ctx.fill(CGRect(x: center, y: 0, width: Self.cellSize, height: side))
        ctx.fill(CGRect(x: 0, y: center, width: side, height: Self.cellSize))
        ctx.restoreGState()

        let centerRect = CGRect(x: center, y: center, width: Self.cellSize, height: Self.cellSize)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(centerRect.insetBy(dx: -0.75, dy: -0.75))
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(centerRect.insetBy(dx: -1.9, dy: -1.9))

        // Info row: color swatch, hex and coordinates.
        let infoTop = side + 6
        if let color {
            let swatch = CGRect(x: 8, y: infoTop + 4, width: 12, height: 12)
            ctx.setFillColor(CGColor(srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: 1))
            ctx.fill(swatch)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.5).cgColor)
            ctx.setLineWidth(0.5)
            ctx.stroke(swatch)
            let hex = NSAttributedString(
                string: color.hexString,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.white,
                ])
            hex.draw(at: CGPoint(x: 26, y: infoTop + 2))
        }
        let coordinates = NSAttributedString(
            string: pointLabel,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.65),
            ])
        coordinates.draw(at: CGPoint(x: 8, y: infoTop + 17))
        let hint = NSAttributedString(
            string: L("C/⇧C"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.5),
            ])
        let hintWidth = ceil(hint.size().width) + 7
        let hintRect = CGRect(x: side - hintWidth - 7, y: infoTop + 4, width: hintWidth, height: 13)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: hintRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.strokePath()
        hint.draw(at: CGPoint(x: hintRect.minX + 3.5, y: hintRect.minY + 1))
    }
}
