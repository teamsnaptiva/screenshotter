import AppKit
import CoreGraphics

/// Writes captures to the general pasteboard.
@MainActor
public enum PasteboardWriter {
    /// Copies `image` to the pasteboard.
    ///
    /// PNG and TIFF are promised and encoded only when a receiving app asks for them, so copying a 5K capture returns
    /// immediately. In the background the image is compressed to PNG and the uncompressed bitmap is released, so
    /// keeping a capture on the clipboard costs a few megabytes instead of tens. AppKit fulfils outstanding promises
    /// before the app quits.
    @discardableResult
    public static func write(image: CGImage, pointScale: CGFloat, pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        let provider = LazyImageProvider(image: image, pointScale: pointScale)
        item.setDataProvider(provider, forTypes: [.png, .tiff])
        let written = pasteboard.writeObjects([item])
        let box = ImageBox(image)
        Task.detached(priority: .utility) {
            guard let png = try? ImageEncoder.encode(box.image, format: .png, pointScale: pointScale) else { return }
            await MainActor.run { provider.compress(to: png) }
        }
        return written
    }

    /// Copies plain text.
    @discardableResult
    public static func write(text: String, pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Copies a file (such as a movie) so it can be pasted into Finder, Mail, Messages or Slack.
    @discardableResult
    public static func write(fileURL: URL, pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([fileURL as NSURL])
    }
}

/// Encodes PNG/TIFF data on demand. Pasteboard callbacks arrive on the main thread.
private final class LazyImageProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private var image: CGImage?
    private var pngData: Data?
    private let pointScale: CGFloat

    init(image: CGImage, pointScale: CGFloat) {
        self.image = image
        self.pointScale = pointScale
    }

    /// Replaces the bitmap with its PNG encoding to reduce memory while the capture stays on the clipboard.
    @MainActor
    func compress(to png: Data) {
        pngData = png
        image = nil
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        let data: Data?
        switch type {
        case .png:
            data = pngData ?? currentImage().flatMap { try? ImageEncoder.encode($0, format: .png, pointScale: pointScale) }
        case .tiff:
            data = currentImage().flatMap { try? ImageEncoder.encode($0, format: .tiff, pointScale: pointScale) }
        default:
            data = nil
        }
        if let data { item.setData(data, forType: type) }
    }

    private func currentImage() -> CGImage? {
        if let image { return image }
        guard let pngData else { return nil }
        return ImageEncoder.load(data: pngData)?.image
    }
}
