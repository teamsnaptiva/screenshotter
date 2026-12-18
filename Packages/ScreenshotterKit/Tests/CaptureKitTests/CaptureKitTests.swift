import CoreGraphics
import Foundation
import Testing

@testable import CaptureKit

@Suite("Screen geometry")
struct ScreenGeometryTests {
    // Primary 1728×1117 display with a secondary 1920×1080 display to its right, bottom-aligned.
    let primaryHeight: CGFloat = 1117
    let secondary = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    @Test func cgToAppKitRoundTrip() {
        let cg = CGRect(x: 100, y: 50, width: 300, height: 200)
        let appKit = ScreenGeometry.appKitRect(fromCG: cg, primaryScreenHeight: primaryHeight)
        #expect(appKit == CGRect(x: 100, y: 867, width: 300, height: 200))
        #expect(ScreenGeometry.cgRect(fromAppKit: appKit, primaryScreenHeight: primaryHeight) == cg)
    }

    @Test func localCoordinatesOnSecondaryDisplay() {
        // A window at the top-left of the secondary display in CG space: y = 1117 - 1080 = 37.
        let cg = CGRect(x: 1728, y: 37, width: 400, height: 300)
        let local = ScreenGeometry.localRect(fromCG: cg, screenFrame: secondary, primaryScreenHeight: primaryHeight)
        #expect(local == CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(ScreenGeometry.cgRect(fromLocal: local, screenFrame: secondary, primaryScreenHeight: primaryHeight) == cg)
    }

    @Test func localPointConversion() {
        let point = ScreenGeometry.localPoint(fromAppKit: CGPoint(x: 1828, y: 1000), screenFrame: secondary)
        #expect(point == CGPoint(x: 100, y: 80))
    }

    @Test func pixelRectIsClampedAndScaled() {
        let pixel = ScreenGeometry.pixelRect(fromLocal: CGRect(x: 10.25, y: 5, width: 100, height: 2000), scale: 2, imageSize: CGSize(width: 400, height: 400))
        #expect(pixel == CGRect(x: 21, y: 10, width: 200, height: 390))
    }
}

@Suite("Window list")
struct WindowListTests {
    func entry(
        id: Int, layer: Int = 0, pid: Int32 = 42, owner: String = "Safari", bounds: CGRect = CGRect(x: 0, y: 25, width: 800, height: 600), alpha: Double = 1
    ) -> [String: Any] {
        [
            kCGWindowNumber as String: NSNumber(value: id),
            kCGWindowLayer as String: NSNumber(value: layer),
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowOwnerName as String: owner,
            kCGWindowName as String: "Apple",
            kCGWindowAlpha as String: NSNumber(value: alpha),
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
        ]
    }

    @Test func parsesNormalWindows() throws {
        let info = try #require(WindowList.parse(entry(id: 7), primaryScreenHeight: 1117, excludedPID: nil))
        #expect(info.id == 7)
        #expect(info.frame == CGRect(x: 0, y: 492, width: 800, height: 600))
        #expect(info.displayName == "Safari — Apple")
    }

    @Test func filtersOwnTransparentAndTinyWindows() {
        #expect(WindowList.parse(entry(id: 1, pid: 99), primaryScreenHeight: 1117, excludedPID: 99) == nil)
        #expect(WindowList.parse(entry(id: 2, alpha: 0), primaryScreenHeight: 1117, excludedPID: nil) == nil)
        #expect(WindowList.parse(entry(id: 3, bounds: CGRect(x: 0, y: 0, width: 10, height: 10)), primaryScreenHeight: 1117, excludedPID: nil) == nil)
        #expect(WindowList.parse(entry(id: 4, layer: 1000), primaryScreenHeight: 1117, excludedPID: nil) == nil)
    }

    @Test func ignoresDockAndFullScreenOverlays() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let dock = entry(id: 5, layer: 20, owner: "Dock", bounds: screen)
        #expect(WindowList.parse(dock, primaryScreenHeight: 1117, excludedPID: nil, screenFrames: [screen]) == nil)
        let overlay = entry(id: 6, layer: 25, owner: "SomeHUD", bounds: screen)
        #expect(WindowList.parse(overlay, primaryScreenHeight: 1117, excludedPID: nil, screenFrames: [screen]) == nil)
        // A normal full-screen app window is still a valid target.
        let fullScreenApp = entry(id: 7, layer: 0, owner: "Safari", bounds: screen)
        #expect(WindowList.parse(fullScreenApp, primaryScreenHeight: 1117, excludedPID: nil, screenFrames: [screen]) != nil)
    }

    @Test func frontMostWindowWins() {
        let front = WindowInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), title: "", ownerName: "A", ownerPID: 1, layer: 0)
        let back = WindowInfo(id: 2, frame: CGRect(x: 0, y: 0, width: 500, height: 500), title: "", ownerName: "B", ownerPID: 2, layer: 0)
        #expect(WindowList.window(at: CGPoint(x: 50, y: 50), in: [front, back])?.id == 1)
        #expect(WindowList.window(at: CGPoint(x: 300, y: 300), in: [front, back])?.id == 2)
        #expect(WindowList.window(at: CGPoint(x: 900, y: 900), in: [front, back]) == nil)
    }
}

/// Builds an sRGB image from a closure returning (r, g, b) for each pixel (top-left origin).
func makeImage(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
    var data = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let (r, g, b) = pixel(x, y)
            let index = (y * width + x) * 4
            data[index] = r; data[index + 1] = g; data[index + 2] = b; data[index + 3] = 255
        }
    }
    let provider = CGDataProvider(data: Data(data) as CFData)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

@Suite("Pixel sampler")
struct PixelSamplerTests {
    @Test func readsTopLeftOrientedPixels() throws {
        let image = makeImage(width: 4, height: 4) { x, y in (UInt8(x * 60), UInt8(y * 60), 7) }
        let color = try #require(PixelSampler.color(in: image, atPixel: CGPoint(x: 2, y: 3)))
        #expect(color.red == 120)
        #expect(color.green == 180)
        #expect(color.hexString == "#78B407")
        #expect(PixelSampler.color(in: image, atPixel: CGPoint(x: 9, y: 0)) == nil)
    }

    @Test func formatsTheSRGBPixelUnderFractionalCoordinates() throws {
        let image = makeImage(width: 2, height: 1) { x, _ in x == 0 ? (58, 123, 255) : (0, 0, 0) }
        let color = try #require(PixelSampler.color(in: image, atPixel: CGPoint(x: 0.99, y: 0)))
        #expect(color.hexString == "#3A7BFF")
        #expect(color.rgbString == "rgb(58, 123, 255)")
        #expect(PixelSampler.color(in: image, atPixel: CGPoint(x: 1, y: 0))?.rgbString == "rgb(0, 0, 0)")
    }

    @Test func neighborhoodPadsAtEdges() throws {
        let image = makeImage(width: 10, height: 10) { _, _ in (255, 0, 0) }
        let crop = try #require(PixelSampler.neighborhood(of: image, aroundPixel: .zero, radius: 3))
        #expect(crop.width == 7 && crop.height == 7)
        let inner = try #require(PixelSampler.neighborhood(of: image, aroundPixel: CGPoint(x: 5, y: 5), radius: 2))
        #expect(inner.width == 5)
    }
}

@Suite("Scroll stitcher")
struct ScrollStitcherTests {
    /// A tall "page" of unique, textured rows (deterministic pseudo-random noise, like real content).
    static let page: CGImage = makeImage(width: 120, height: 900) { x, y in
        func hash(_ value: Int) -> UInt8 {
            var v = UInt64(truncatingIfNeeded: value) &* 0x9E37_79B9_7F4A_7C15
            v ^= v >> 29
            v = v &* 0xBF58_476D_1CE4_E5B9
            v ^= v >> 32
            return UInt8(truncatingIfNeeded: v)
        }
        // Blocks of 4×3 pixels so the coarse search sees structure.
        let block = hash((y / 3) * 1000 + x / 4)
        return (block, hash(y * 7 + x / 6), hash(y / 2 + 5000))
    }

    /// A viewport of the page scrolled to `offset`, optionally with a fixed header and footer.
    static func frame(offset: Int, height: Int = 300, header: Int = 0, footer: Int = 0) -> CGImage {
        let ctx = CGContext(
            data: nil, width: 120, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let crop = page.cropping(to: CGRect(x: 0, y: offset, width: 120, height: height))!
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 120, height: height))
        if header > 0 {
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: height - header, width: 120, height: header))
        }
        if footer > 0 {
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.4, blue: 0.1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: footer))
        }
        return ctx.makeImage()!
    }

    @Test func stitchesPlainScrolling() throws {
        let stitcher = ScrollStitcher()
        #expect(stitcher.append(Self.frame(offset: 0)) == .started)
        #expect(stitcher.append(Self.frame(offset: 0)) == .unchanged)
        #expect(stitcher.append(Self.frame(offset: 120)) == .appended(rows: 120))
        #expect(stitcher.append(Self.frame(offset: 250)) == .appended(rows: 130))
        let image = try #require(stitcher.makeImage())
        #expect(image.height == 550)
        // The stitched image must equal the page's first 550 rows.
        let expected = Self.page.cropping(to: CGRect(x: 0, y: 0, width: 120, height: 550))!
        #expect(Self.rows(image) == Self.rows(expected))
    }

    @Test func keepsStickyHeaderAndFooterOnce() throws {
        let stitcher = ScrollStitcher()
        stitcher.append(Self.frame(offset: 0, header: 40, footer: 30))
        #expect(stitcher.append(Self.frame(offset: 100, header: 40, footer: 30)) == .appended(rows: 100))
        #expect(stitcher.append(Self.frame(offset: 180, header: 40, footer: 30)) == .appended(rows: 80))
        let image = try #require(stitcher.makeImage())
        #expect(image.height == 300 + 180)
    }

    @Test func reportsLostTrackWhenJumpingTooFar() {
        let stitcher = ScrollStitcher()
        stitcher.append(Self.frame(offset: 0))
        #expect(stitcher.append(Self.frame(offset: 600)) == .lostTrack)
        // Recovers when the content comes back within range.
        #expect(stitcher.append(Self.frame(offset: 150)) == .appended(rows: 150))
    }

    @Test func respectsMaximumHeight() {
        let stitcher = ScrollStitcher(maximumHeight: 400)
        stitcher.append(Self.frame(offset: 0))
        #expect(stitcher.append(Self.frame(offset: 150)) == .limitReached)
        #expect(stitcher.stitchedHeight == 400)
    }

    static func rows(_ image: CGImage) -> [UInt8] {
        ScrollStitcher.luma(of: image) ?? []
    }
}
