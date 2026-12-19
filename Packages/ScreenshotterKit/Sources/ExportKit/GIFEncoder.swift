import CoreGraphics
import Foundation

/// Writes animated GIFs tuned for screen recordings.
///
/// - Every frame gets its own palette (median cut over the colors that changed), so UI colors stay accurate.
/// - Pixels that did not change since the previous frame are transparent and only the changed rectangle is stored,
///   which keeps typical screen recordings small.
/// - Ordered dithering is optional: off keeps text and UI crisp; on smooths gradients and video.
public final class GIFEncoder {
    public struct Options: Equatable, Sendable {
        /// Applies a 4×4 ordered dither before quantizing.
        public var dithering: Bool
        /// Number of times the animation repeats; 0 loops forever.
        public var loopCount: Int

        public init(dithering: Bool = false, loopCount: Int = 0) {
            self.dithering = dithering
            self.loopCount = loopCount
        }
    }

    public let width: Int
    public let height: Int
    private let options: Options
    private let handle: FileHandle
    private let url: URL
    private var previous: [UInt8]?
    private var pending: PendingFrame?
    /// Delay owed to frames because GIF delays are whole centiseconds.
    private var delayRemainder: Double = 0
    public private(set) var frameCount = 0

    /// A frame waiting to be written, so that identical following frames can extend its delay.
    private struct PendingFrame {
        var rect: (x: Int, y: Int, width: Int, height: Int)
        var palette: [UInt8]
        var indices: [UInt8]
        var delay: Double
        var hasTransparency: Bool
    }

    public init(url: URL, width: Int, height: Int, options: Options = Options()) throws {
        precondition(width > 0 && height > 0 && width <= 65_535 && height <= 65_535)
        self.url = url
        self.width = width
        self.height = height
        self.options = options
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        var header = Data("GIF89a".utf8)
        header.append(contentsOf: Self.uint16(width) + Self.uint16(height))
        // No global color table; every frame carries its own.
        header.append(contentsOf: [0x70, 0, 0])
        // NETSCAPE2.0 application extension: loop count.
        header.append(contentsOf: [0x21, 0xFF, 0x0B])
        header.append(Data("NETSCAPE2.0".utf8))
        header.append(contentsOf: [0x03, 0x01] + Self.uint16(options.loopCount) + [0x00])
        try handle.write(contentsOf: header)
    }

    /// Adds a frame shown for `delay` seconds. The image is drawn at the encoder's size.
    public func add(_ image: CGImage, delay: Double) throws {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw CocoaError(.fileWriteUnknown) }
        try add(rgbx: pixels, delay: delay)
    }

    /// Adds a frame of RGBX pixels (4 bytes per pixel, alpha ignored, top row first).
    public func add(rgbx pixels: [UInt8], delay: Double) throws {
        precondition(pixels.count == width * height * 4)
        let changed = changedRect(pixels)
        guard let changed else {
            // Nothing moved: show the previous frame longer.
            pending?.delay += delay
            if pending == nil { delayRemainder += delay }
            return
        }
        try flushPending()
        let frame = quantize(pixels, in: changed, transparentUnchanged: previous != nil)
        pending = PendingFrame(rect: changed, palette: frame.palette, indices: frame.indices, delay: delay + delayRemainder, hasTransparency: previous != nil)
        delayRemainder = 0
        previous = pixels
    }

    /// Writes the remaining frame and closes the file.
    public func finish() throws {
        try flushPending()
        try handle.write(contentsOf: Data([0x3B]))
        try handle.close()
    }

    // MARK: - Frames

    private func changedRect(_ pixels: [UInt8]) -> (x: Int, y: Int, width: Int, height: Int)? {
        guard let previous else { return (0, 0, width, height) }
        var minX = width, minY = height, maxX = -1, maxY = -1
        pixels.withUnsafeBufferPointer { current in
            previous.withUnsafeBufferPointer { old in
                for y in 0..<height {
                    let row = y * width * 4
                    var x = 0
                    while x < width {
                        let offset = row + x * 4
                        if current[offset] != old[offset] || current[offset + 1] != old[offset + 1] || current[offset + 2] != old[offset + 2] {
                            if x < minX { minX = x }
                            if x > maxX { maxX = x }
                            if y < minY { minY = y }
                            maxY = y
                        }
                        x += 1
                    }
                }
            }
        }
        guard maxX >= 0 else { return nil }
        return (minX, minY, maxX - minX + 1, maxY - minY + 1)
    }

    /// Index 255 marks unchanged (transparent) pixels when frames are deltas.
    static let transparentIndex: UInt8 = 255

    private static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    private func quantize(
        _ pixels: [UInt8], in rect: (x: Int, y: Int, width: Int, height: Int), transparentUnchanged: Bool
    )
        -> (palette: [UInt8], indices: [UInt8])
    {
        let maximumColors = transparentUnchanged ? 255 : 256
        var counts = [Int](repeating: 0, count: 32_768)
        var sums = [Int](repeating: 0, count: 32_768 * 3)
        var bins = [Int32](repeating: -1, count: rect.width * rect.height)
        let previous = self.previous
        let dither = options.dithering
        for y in 0..<rect.height {
            for x in 0..<rect.width {
                let offset = ((rect.y + y) * width + rect.x + x) * 4
                if transparentUnchanged, let previous, pixels[offset] == previous[offset], pixels[offset + 1] == previous[offset + 1],
                    pixels[offset + 2] == previous[offset + 2]
                {
                    continue
                }
                var r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
                if dither {
                    let threshold = Self.bayer[(y & 3) * 4 + (x & 3)] - 8
                    r = min(255, max(0, r + threshold))
                    g = min(255, max(0, g + threshold))
                    b = min(255, max(0, b + threshold))
                }
                let bin = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
                counts[bin] += 1
                sums[bin * 3] += r
                sums[bin * 3 + 1] += g
                sums[bin * 3 + 2] += b
                bins[y * rect.width + x] = Int32(bin)
            }
        }
        let palette = Self.medianCut(counts: counts, sums: sums, maximumColors: maximumColors)
        var lookup = [Int16](repeating: -1, count: 32_768)
        var indices = [UInt8](repeating: Self.transparentIndex, count: rect.width * rect.height)
        for index in 0..<bins.count {
            let bin = Int(bins[index])
            guard bin >= 0 else { continue }
            var paletteIndex = lookup[bin]
            if paletteIndex < 0 {
                let r = sums[bin * 3] / max(1, counts[bin])
                let g = sums[bin * 3 + 1] / max(1, counts[bin])
                let b = sums[bin * 3 + 2] / max(1, counts[bin])
                paletteIndex = Int16(Self.nearest(r, g, b, in: palette))
                lookup[bin] = paletteIndex
            }
            indices[index] = UInt8(paletteIndex)
        }
        var table = [UInt8](repeating: 0, count: 256 * 3)
        for (index, color) in palette.enumerated() {
            table[index * 3] = UInt8(color.0)
            table[index * 3 + 1] = UInt8(color.1)
            table[index * 3 + 2] = UInt8(color.2)
        }
        return (table, indices)
    }

    static func nearest(_ r: Int, _ g: Int, _ b: Int, in palette: [(Int, Int, Int)]) -> Int {
        var best = 0
        var bestDistance = Int.max
        for (index, color) in palette.enumerated() {
            // Weighted toward green, which the eye sees best.
            let dr = r - color.0, dg = g - color.1, db = b - color.2
            let distance = 2 * dr * dr + 4 * dg * dg + 3 * db * db
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }

    /// Median cut over 15-bit color bins: repeatedly splits the box with the most pixels × widest range.
    static func medianCut(counts: [Int], sums: [Int], maximumColors: Int) -> [(Int, Int, Int)] {
        struct Box {
            var bins: [Int]
            var population: Int
        }
        let used = counts.indices.filter { counts[$0] > 0 }
        guard !used.isEmpty else { return [(0, 0, 0)] }
        func channel(_ bin: Int, _ axis: Int) -> Int {
            switch axis {
            case 0: (bin >> 10) & 31
            case 1: (bin >> 5) & 31
            default: bin & 31
            }
        }
        func range(_ box: Box) -> (axis: Int, span: Int) {
            var best = (0, -1)
            for axis in 0..<3 {
                var low = 31, high = 0
                for bin in box.bins {
                    let value = channel(bin, axis)
                    low = min(low, value)
                    high = max(high, value)
                }
                if high - low > best.1 { best = (axis, high - low) }
            }
            return best
        }
        var boxes = [Box(bins: used, population: used.reduce(0) { $0 + counts[$1] })]
        while boxes.count < maximumColors {
            var candidate = -1
            var bestScore = 0
            for (index, box) in boxes.enumerated() where box.bins.count > 1 {
                let score = box.population * (range(box).span + 1)
                if score > bestScore {
                    bestScore = score
                    candidate = index
                }
            }
            guard candidate >= 0 else { break }
            let box = boxes.remove(at: candidate)
            let axis = range(box).axis
            let sorted = box.bins.sorted { channel($0, axis) < channel($1, axis) }
            var running = 0
            var split = 1
            for (index, bin) in sorted.enumerated() {
                running += counts[bin]
                if running * 2 >= box.population {
                    split = min(sorted.count - 1, max(1, index + 1))
                    break
                }
            }
            let low = Array(sorted[..<split])
            let high = Array(sorted[split...])
            boxes.append(Box(bins: low, population: low.reduce(0) { $0 + counts[$1] }))
            boxes.append(Box(bins: high, population: high.reduce(0) { $0 + counts[$1] }))
        }
        return boxes.map { box in
            var r = 0, g = 0, b = 0
            for bin in box.bins {
                r += sums[bin * 3]
                g += sums[bin * 3 + 1]
                b += sums[bin * 3 + 2]
            }
            let total = max(1, box.population)
            return (r / total, g / total, b / total)
        }
    }

    private func flushPending() throws {
        guard let frame = pending else { return }
        pending = nil
        var data = Data()
        // GIF delays are centiseconds; carry the rounding error into the next frame so the total stays exact.
        let centiseconds = max(2, Int((frame.delay * 100).rounded()))
        // Graphic control extension: disposal "do not dispose" keeps unchanged pixels from earlier frames.
        let packed: UInt8 = (1 << 2) | (frame.hasTransparency ? 1 : 0)
        data.append(contentsOf: [0x21, 0xF9, 0x04, packed] + Self.uint16(centiseconds) + [Self.transparentIndex, 0x00])
        data.append(0x2C)
        data.append(contentsOf: Self.uint16(frame.rect.x) + Self.uint16(frame.rect.y) + Self.uint16(frame.rect.width) + Self.uint16(frame.rect.height))
        // Local color table of 256 entries.
        data.append(0x87)
        data.append(contentsOf: frame.palette)
        data.append(8)
        let compressed = Self.lzw(frame.indices)
        var offset = 0
        while offset < compressed.count {
            let length = min(255, compressed.count - offset)
            data.append(UInt8(length))
            data.append(contentsOf: compressed[offset..<(offset + length)])
            offset += length
        }
        data.append(0)
        try handle.write(contentsOf: data)
        frameCount += 1
    }

    /// GIF-flavoured LZW with an 8-bit alphabet and variable code sizes up to 12 bits.
    static func lzw(_ indices: [UInt8]) -> [UInt8] {
        let clear = 256
        let end = 257
        var output: [UInt8] = []
        output.reserveCapacity(indices.count / 2)
        var bitBuffer = 0
        var bitCount = 0
        var codeSize = 9
        var next = 258
        // children[prefix * 256 + byte] = code, or -1.
        var children = [Int16](repeating: -1, count: 4096 * 256)

        func emit(_ code: Int) {
            bitBuffer |= code << bitCount
            bitCount += codeSize
            while bitCount >= 8 {
                output.append(UInt8(bitBuffer & 0xFF))
                bitBuffer >>= 8
                bitCount -= 8
            }
        }
        emit(clear)
        guard var prefix = indices.first.map(Int.init) else {
            emit(end)
            if bitCount > 0 { output.append(UInt8(bitBuffer & 0xFF)) }
            return output
        }
        var touched: [Int] = []
        for byte in indices.dropFirst() {
            let key = prefix * 256 + Int(byte)
            let child = children[key]
            if child >= 0 {
                prefix = Int(child)
                continue
            }
            emit(prefix)
            if next < 4096 {
                children[key] = Int16(next)
                touched.append(key)
                next += 1
                if next > (1 << codeSize), codeSize < 12 { codeSize += 1 }
            }
            if next >= 4096 {
                emit(clear)
                for key in touched { children[key] = -1 }
                touched.removeAll(keepingCapacity: true)
                next = 258
                codeSize = 9
            }
            prefix = Int(byte)
        }
        emit(prefix)
        // The decoder adds one more entry after this code; follow it so the end code uses the size it expects.
        next += 1
        if next > (1 << codeSize), codeSize < 12 { codeSize += 1 }
        emit(end)
        if bitCount > 0 { output.append(UInt8(bitBuffer & 0xFF)) }
        return output
    }

    private static func uint16(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }
}
