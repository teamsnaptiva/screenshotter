import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import ExportKit

@Suite("GIF encoder")
struct GIFEncoderTests {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("gif-\(UUID().uuidString).gif")

    /// RGBX pixels: a gradient background with a solid square at `square`.
    private func frame(width: Int, height: Int, square: CGRect, color: (UInt8, UInt8, UInt8)) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                if square.contains(CGPoint(x: x, y: y)) {
                    (pixels[offset], pixels[offset + 1], pixels[offset + 2]) = color
                } else {
                    pixels[offset] = UInt8(x * 255 / max(1, width - 1))
                    pixels[offset + 1] = UInt8(y * 255 / max(1, height - 1))
                    pixels[offset + 2] = 200
                }
            }
        }
        return pixels
    }

    private func decodedPixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    @Test func roundTripsThroughImageIO() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let width = 120
        let height = 80
        let encoder = try GIFEncoder(url: url, width: width, height: height)
        let first = frame(width: width, height: height, square: CGRect(x: 10, y: 10, width: 20, height: 20), color: (255, 0, 0))
        try encoder.add(rgbx: first, delay: 0.1)
        // An identical frame is merged into the previous one's delay.
        try encoder.add(rgbx: first, delay: 0.1)
        try encoder.add(rgbx: frame(width: width, height: height, square: CGRect(x: 60, y: 30, width: 20, height: 20), color: (0, 0, 255)), delay: 0.25)
        try encoder.finish()
        #expect(encoder.frameCount == 2)

        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 2)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? gif?[kCGImagePropertyGIFDelayTime] as? Double
        #expect(abs((delay ?? 0) - 0.2) < 0.011)

        let second = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        #expect(second.width == width)
        // The new blue square is drawn, and the gradient outside the changed area is still there from frame one.
        let blue = decodedPixel(second, x: 70, y: 40)
        #expect(blue.2 > 220 && blue.0 < 30)
        // Where the red square was, the second frame shows the gradient again.
        let uncovered = decodedPixel(second, x: 15, y: 15)
        #expect(abs(uncovered.0 - 15 * 255 / 119) < 24 && abs(uncovered.2 - 200) < 24)
        let background = decodedPixel(second, x: 100, y: 70)
        #expect(abs(background.0 - 100 * 255 / 119) < 24)
        #expect(abs(background.1 - 70 * 255 / 79) < 24)
    }

    @Test func compressesLargeFramesAcrossDictionaryResets() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let width = 640
        let height = 360
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt32 = 7
        for index in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[index] = UInt8(truncatingIfNeeded: seed >> 24)
            pixels[index + 1] = UInt8(truncatingIfNeeded: seed >> 16)
            pixels[index + 2] = UInt8(truncatingIfNeeded: seed >> 8)
        }
        let encoder = try GIFEncoder(url: url, width: width, height: height, options: .init(dithering: true))
        try encoder.add(rgbx: pixels, delay: 0.5)
        try encoder.finish()
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width && image.height == height)
        // Decoding the whole frame proves every LZW code had the size the decoder expected.
        let pixel = decodedPixel(image, x: width - 1, y: height - 1)
        #expect(pixel.0 + pixel.1 + pixel.2 > 0)
    }

    @Test func lzwMatchesAReferenceDecoder() {
        var seed: UInt32 = 3
        let indices: [UInt8] = (0..<20_000).map { _ in
            seed = seed &* 1_103_515_245 &+ 12_345
            return UInt8(truncatingIfNeeded: (seed >> 16) % 7)
        }
        #expect(Self.decodeLZW(GIFEncoder.lzw(indices), count: indices.count) == indices)
    }

    @Test func medianCutKeepsDistinctColors() {
        var counts = [Int](repeating: 0, count: 32_768)
        var sums = [Int](repeating: 0, count: 32_768 * 3)
        for (r, g, b) in [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255)] {
            let bin = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
            counts[bin] = 10
            sums[bin * 3] = r * 10
            sums[bin * 3 + 1] = g * 10
            sums[bin * 3 + 2] = b * 10
        }
        let palette = GIFEncoder.medianCut(counts: counts, sums: sums, maximumColors: 255)
        #expect(palette.count == 4)
        #expect(palette.contains { $0 == (255, 0, 0) })
        #expect(palette.contains { $0 == (255, 255, 255) })
    }

    /// A straightforward GIF LZW decoder used to check the encoder independently of ImageIO.
    static func decodeLZW(_ data: [UInt8], count: Int) -> [UInt8] {
        var output: [UInt8] = []
        var dictionary: [[UInt8]] = (0..<256).map { [UInt8($0)] } + [[], []]
        var codeSize = 9
        var bitBuffer = 0
        var bitCount = 0
        var position = 0
        var previous: [UInt8]?
        while output.count < count {
            while bitCount < codeSize, position < data.count {
                bitBuffer |= Int(data[position]) << bitCount
                bitCount += 8
                position += 1
            }
            guard bitCount >= codeSize else { break }
            let code = bitBuffer & ((1 << codeSize) - 1)
            bitBuffer >>= codeSize
            bitCount -= codeSize
            if code == 256 {
                dictionary = (0..<256).map { [UInt8($0)] } + [[], []]
                codeSize = 9
                previous = nil
                continue
            }
            if code == 257 { break }
            let entry: [UInt8]
            if code < dictionary.count {
                entry = dictionary[code]
            } else if let previous {
                entry = previous + [previous[0]]
            } else {
                break
            }
            output.append(contentsOf: entry)
            if let previous, dictionary.count < 4096 {
                dictionary.append(previous + [entry[0]])
                if dictionary.count == (1 << codeSize), codeSize < 12 { codeSize += 1 }
            }
            previous = entry
        }
        return output
    }
}

@Suite("History recordings")
@MainActor
struct HistoryRecordingTests {
    @Test func olderEntriesDecodeAsScreenshots() throws {
        let json = #"[{"id":"7C3D2B0E-1F1A-4E57-9A8B-2D6C5F4E3A21","createdAt":"2026-12-01T10:00:00Z","pixelWidth":10,"pixelHeight":20}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([HistoryItem].self, from: Data(json.utf8))
        #expect(items.first?.mediaKind == .image)
        #expect(items.first?.isRecording == false)
    }

    @Test func recordingsKeepTheirFileAndDuration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("History-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)
        let movie = directory.appendingPathComponent("Movie.mp4")
        FileManager.default.createFile(atPath: movie.path, contents: Data([0]))
        let item = store.addRecording(
            fileURL: movie, kind: .video, poster: nil, pixelWidth: 1920, pixelHeight: 1080, duration: 42, createdAt: Date(), sourceApplication: "Xcode")
        #expect(store.items.first?.id == item.id)
        #expect(item.isRecording && item.fileExists)
        #expect(item.duration == 42)
        #expect(store.search("Xcode").count == 1)
    }
}
