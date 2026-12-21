import CoreGraphics
import Foundation
import os

/// Built-in wallpapers: soft mesh gradients drawn in code, so they need no image files, carry no licensing and stay
/// sharp at any size.
public struct Wallpaper: Identifiable, Equatable, Sendable {
    /// A colored glow centred at a normalized point (0…1, top-left origin).
    public struct Blob: Equatable, Sendable {
        public var center: CGPoint
        /// Radius as a fraction of the longer canvas side.
        public var radius: CGFloat
        public var color: RGBAColor
    }

    public var id: String
    public var base: RGBAColor
    public var blobs: [Blob]

    private static func hex(_ value: String) -> RGBAColor { RGBAColor(hex: value) ?? .black }

    private static func blob(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: String) -> Blob {
        Blob(center: CGPoint(x: x, y: y), radius: radius, color: hex(color))
    }

    public static let all: [Wallpaper] = [
        Wallpaper(
            id: "dusk", base: hex("#1B1035"), blobs: [blob(0.15, 0.2, 0.75, "#6D3BF5"), blob(0.85, 0.3, 0.6, "#E24A9B"), blob(0.55, 0.95, 0.7, "#2E5BFF")]),
        Wallpaper(
            id: "lagoon", base: hex("#062A36"), blobs: [blob(0.1, 0.9, 0.7, "#00B3A4"), blob(0.8, 0.15, 0.65, "#2F80ED"), blob(0.55, 0.55, 0.45, "#56CCF2")]),
        Wallpaper(
            id: "ember", base: hex("#2A0B0B"), blobs: [blob(0.2, 0.25, 0.7, "#FF6B35"), blob(0.85, 0.75, 0.7, "#C9184A"), blob(0.6, 0.1, 0.4, "#FFB347")]),
        Wallpaper(
            id: "meadow", base: hex("#0D2618"), blobs: [blob(0.25, 0.8, 0.75, "#2EC27E"), blob(0.8, 0.2, 0.6, "#A3E635"), blob(0.95, 0.9, 0.5, "#0EA5E9")]),
        Wallpaper(
            id: "aurora", base: hex("#07111F"), blobs: [blob(0.1, 0.15, 0.6, "#22D3EE"), blob(0.5, 0.6, 0.65, "#8B5CF6"), blob(0.9, 0.2, 0.55, "#34D399")]),
        Wallpaper(
            id: "peach", base: hex("#F6D5C3"), blobs: [blob(0.2, 0.2, 0.7, "#FFB4A2"), blob(0.85, 0.7, 0.7, "#FCD5CE"), blob(0.55, 0.95, 0.55, "#E5989B")]),
        Wallpaper(
            id: "glacier", base: hex("#DCE7F5"), blobs: [blob(0.15, 0.8, 0.7, "#A5C8FF"), blob(0.85, 0.2, 0.65, "#C7D2FE"), blob(0.55, 0.45, 0.45, "#E0F2FE")]),
        Wallpaper(
            id: "graphite", base: hex("#111214"), blobs: [blob(0.2, 0.2, 0.75, "#2A2D34"), blob(0.85, 0.85, 0.7, "#1F2933"), blob(0.7, 0.25, 0.4, "#3B3F48")]),
    ]

    public static func named(_ id: String) -> Wallpaper? { all.first { $0.id == id } }

    private struct CachedImage: @unchecked Sendable {
        let image: CGImage
    }

    private static let cache = OSAllocatedUnfairLock(initialState: [String: CachedImage]())

    /// The wallpaper drawn at `size` pixels (cached per size).
    public func image(size: CGSize) -> CGImage? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let key = "\(id)-\(width)x\(height)"
        if let cached = Self.cache.withLock({ $0[key] }) { return cached.image }
        guard let image = render(width: width, height: height) else { return nil }
        Self.cache.withLock { cache in
            if cache.count > 24 { cache.removeAll() }
            cache[key] = CachedImage(image: image)
        }
        return image
    }

    private func render(width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let size = CGSize(width: width, height: height)
        let longer = max(size.width, size.height)
        context.setFillColor(base.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        for blob in blobs {
            let center = CGPoint(x: blob.center.x * size.width, y: (1 - blob.center.y) * size.height)
            let radius = blob.radius * longer
            let opaque = blob.color.withAlpha(0.95).cgColor
            let clear = blob.color.withAlpha(0).cgColor
            guard let gradient = CGGradient(colorsSpace: space, colors: [opaque, clear] as CFArray, locations: [0, 1]) else { continue }
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
        // A faint, deterministic grain keeps large gradients from banding.
        var seed: UInt32 = 0x9E37_79B9
        let dots = width * height / 220
        for _ in 0..<dots {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = CGFloat(seed % UInt32(width))
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let y = CGFloat(seed % UInt32(height))
            context.setFillColor(CGColor(gray: (seed >> 31) == 0 ? 0 : 1, alpha: 0.035))
            context.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
        return context.makeImage()
    }
}
