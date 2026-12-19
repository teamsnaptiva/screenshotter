import AnnotationKit
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import ExportKit

func makeImage(width: Int = 64, height: Int = 48, color: CGColor = CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1)) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    ctx.setFillColor(color)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenshotterTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Filename template")
struct FilenameTemplateTests {
    let date: Date = {
        var components = DateComponents()
        components.year = 2026; components.month = 3; components.day = 7
        components.hour = 9; components.minute = 5; components.second = 2
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    @Test func expandsTokens() {
        let name = FilenameTemplate.render(
            "{app} {date} at {time} #{counter} {width}x{height}",
            context: FilenameContext(date: date, applicationName: "Safari", counter: 12, pixelWidth: 100, pixelHeight: 50),
            calendar: Calendar(identifier: .gregorian)
        )
        #expect(name == "Safari 2026-03-07 at 09.05.02 #12 100x50")
    }

    @Test func defaultTemplateIsUsedWhenEmpty() {
        let name = FilenameTemplate.render("", context: FilenameContext(date: date), calendar: Calendar(identifier: .gregorian))
        #expect(name == "Screenshot 2026-03-07 at 09.05.02")
    }

    @Test func sanitizesInvalidCharacters() {
        #expect(FilenameTemplate.sanitize("a/b:c\nd") == "a-b-c-d")
        #expect(FilenameTemplate.sanitize("...hidden") == "hidden")
        #expect(FilenameTemplate.sanitize("   ") == "Screenshot")
    }

    @Test func uniqueURLAvoidsCollisions() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = FilenameTemplate.uniqueURL(in: directory, baseName: "Shot", fileExtension: "png")
        FileManager.default.createFile(atPath: first.path, contents: Data())
        let second = FilenameTemplate.uniqueURL(in: directory, baseName: "Shot", fileExtension: "png")
        #expect(first.lastPathComponent == "Shot.png")
        #expect(second.lastPathComponent == "Shot 2.png")
    }
}

@Suite("Image encoder")
struct ImageEncoderTests {
    @Test(arguments: ImageFormat.encodableCases)
    func encodesEveryFormat(format: ImageFormat) throws {
        let data = try ImageEncoder.encode(makeImage(), format: format, pointScale: 2, quality: 0.8)
        // A flat 64×48 image compresses to only a few dozen bytes in WebP.
        #expect(data.count > (format == .webp ? 20 : 100))
        if format != .pdf {
            let loaded = try #require(ImageEncoder.load(data: data))
            #expect(loaded.image.width == 64)
            #expect(loaded.image.height == 48)
            // WebP has no resolution metadata, so it always opens at 1×.
            #expect(loaded.scale == (format == .webp ? 1 : 2), "DPI metadata should round-trip for \(format)")
        } else {
            let document = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
            let box = try #require(document.page(at: 1)?.getBoxRect(.mediaBox))
            #expect(box.size == CGSize(width: 32, height: 24))
        }
    }

    @Test func webpKeepsTransparencyAndDetail() throws {
        let ctx = CGContext(
            data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5))
        ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
        let lossless = try ImageEncoder.encode(ctx.makeImage()!, format: .webp, pointScale: 1, quality: 1)
        let image = try #require(ImageEncoder.load(data: lossless)?.image)
        #expect(image.width == 120 && image.height == 80)
        #expect(image.alphaInfo != .none && image.alphaInfo != .noneSkipLast)
    }

    @Test func unsupportedFormatsFallBackToPNG() {
        #expect(ImageFormat.encodableCases.contains(.png))
        #expect(ImageFormat.encodableCases.contains(.webp))
        for format in ImageFormat.allCases {
            #expect(format.encodableOrPNG == (format.isEncodable ? format : .png))
        }
    }

    @Test func fileExtensionMapping() {
        #expect(ImageFormat(fileExtension: "JPG") == .jpeg)
        #expect(ImageFormat(fileExtension: "tif") == .tiff)
        #expect(ImageFormat(fileExtension: "gif") == nil)
    }

    @Test func resampleAndThumbnail() throws {
        let image = makeImage(width: 400, height: 200)
        let half = try #require(ImageEncoder.resample(image, factor: 0.5))
        #expect(half.width == 200 && half.height == 100)
        let thumbnail = try #require(ImageEncoder.thumbnail(of: image, maxPixelSize: 100))
        #expect(thumbnail.width == 100 && thumbnail.height == 50)
    }
}

@Suite("Project file")
struct ProjectFileTests {
    @Test func roundTripsDocument() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let assetID = UUID()
        let assetData = try ImageEncoder.encode(makeImage(width: 8, height: 8), format: .png, pointScale: 1)
        var document = AnnotationDocument(baseImage: makeImage(width: 100, height: 60), scale: 2, cropRect: CGRect(x: 5, y: 5, width: 20, height: 10))
        document.annotations = [
            Annotation(shape: .arrow(start: .zero, end: CGPoint(x: 10, y: 10), control: nil)),
            Annotation(shape: .image(CGRect(x: 1, y: 1, width: 4, height: 4), assetID: assetID)),
        ]
        document.assets = [assetID: assetData]
        document.beautify.isEnabled = true
        document.sourceApplication = "Xcode"

        let url = directory.appendingPathComponent("Test.screenshotter")
        try ProjectFile.write(document, to: url)
        let loaded = try ProjectFile.read(from: url)
        #expect(loaded.annotations == document.annotations)
        #expect(loaded.cropRect == document.cropRect)
        #expect(loaded.scale == 2)
        #expect(loaded.beautify == document.beautify)
        #expect(loaded.assets[assetID] == assetData)
        #expect(loaded.sourceApplication == "Xcode")
        #expect(loaded.baseImage.width == 100)
    }

    @Test func rejectsNewerVersions() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Future.screenshotter")
        try ProjectFile.write(AnnotationDocument(baseImage: makeImage(), scale: 1), to: url)
        let manifestURL = url.appendingPathComponent("document.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as! [String: Any]
        json["version"] = 99
        try JSONSerialization.data(withJSONObject: json).write(to: manifestURL)
        #expect(throws: ProjectFileError.self) { try ProjectFile.read(from: url) }
    }
}

@MainActor
@Suite("History store", .serialized)
struct HistoryStoreTests {
    @Test func addsSearchesAndRemoves() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)
        var document = AnnotationDocument(baseImage: makeImage(), scale: 1)
        document.sourceApplication = "Safari"
        let item = store.add(document: document, flattened: makeImage(), savedFileURL: nil)
        #expect(store.items.count == 1)
        store.setRecognizedText("Invoice 2026", for: item.id)
        #expect(store.search("invoice").count == 1)
        #expect(store.search("safari").count == 1)
        #expect(store.search("missing").isEmpty)

        // Files are written in the background.
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: store.projectURL(for: item.id).path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: item.id).path))
        let reloaded = try store.loadDocument(for: item.id)
        #expect(reloaded.sourceApplication == "Safari")

        store.flush()
        let reopened = HistoryStore(directory: directory)
        #expect(reopened.items.first?.recognizedText == "Invoice 2026")

        store.remove([item.id])
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: item.id).path))
    }

    @Test func enforcesRetentionLimit() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)
        store.maximumItems = 3
        for _ in 0..<5 {
            store.add(document: AnnotationDocument(baseImage: makeImage(), scale: 1), flattened: makeImage(), savedFileURL: nil)
        }
        #expect(store.items.count == 3)
    }
}

@Suite("Text recognition")
struct TextRecognizerTests {
    @Test func assemblesLinesInReadingOrder() {
        let fragments = [
            TextRecognizer.TextFragment(text: "world", box: CGRect(x: 0.5, y: 0.8, width: 0.2, height: 0.1)),
            TextRecognizer.TextFragment(text: "Second line", box: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.1)),
            TextRecognizer.TextFragment(text: "Hello", box: CGRect(x: 0.1, y: 0.81, width: 0.2, height: 0.1)),
        ]
        #expect(TextRecognizer.assemble(fragments) == "Hello world\nSecond line")
    }

    @Test func workerTimeoutIsEnforced() {
        // A worker that never answers is terminated after the budget instead of blocking recognition.
        let start = Date()
        let result = TextRecognizer.runWorker(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], image: makeImage(), timeout: 1)
        #expect(result == nil)
        // The worker sleeps for 30 s; finishing well before that proves the timeout works even on a busy CI machine,
        // where starting a process alone can take several seconds.
        #expect(Date().timeIntervalSince(start) < 15)
    }

    @Test func recognizesRenderedText() async throws {
        let width = 600, height = 160
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ("Screenshot 42" as NSString).draw(
            at: CGPoint(x: 30, y: 50), withAttributes: [.font: NSFont.systemFont(ofSize: 56, weight: .bold), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let image = ctx.makeImage()!
        let text = try await TextRecognizer.recognizeText(in: image, languages: ["en-US"])
        #expect(text.contains("Screenshot"))
        #expect(text.contains("42"))
        let automatic = try await TextRecognizer.recognizeText(in: image, languages: nil)
        #expect(automatic.contains("Screenshot"), "automatic language detection returned: \(automatic)")
        // Repeated recognition in one process must keep working (some macOS releases break the accurate recognizer
        // after its first use; the fast recognizer takes over).
        for _ in 0..<3 {
            let again = try await TextRecognizer.recognizeText(in: image)
            #expect(again.contains("42"))
        }
        let fast = try await TextRecognizer.recognizeText(in: image, fast: true)
        #expect(fast.contains("Screenshot"))
    }
}
