import AnnotationKit
import AppKit
import CaptureKit
import Charts
import ExportKit
import Foundation
import ImageIO
import SettingsKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import SharedUI

/// Renders the product screenshots used on the website from the app's real views.
///
/// Run with `MARKETING_DIR=site/images swift test --filter MarketingScreenshots` (from the package directory, pass an
/// absolute path). The captured "content" is a SwiftUI dashboard drawn here; every piece of Screenshotter UI in the
/// images — overlay, handles, toolbars, annotations, loupe, editor, inspector, history — is the shipping code.
@MainActor
@Suite("Marketing screenshots", .serialized, .enabled(if: ProcessInfo.processInfo.environment["MARKETING_DIR"] != nil))
struct MarketingScreenshots {
    static let desktopSize = CGSize(width: 1440, height: 900)
    static let scale: CGFloat = 2

    var outputDirectory: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MARKETING_DIR"]!, isDirectory: true)
    }

    // MARK: - Scenes

    @Test func heroOverlay() async throws {
        let snapshot = try makeDesktopSnapshot()
        let settings = makeSettings()
        let controller = OverlayController(snapshots: [snapshot], windows: [], mode: .annotate, settings: settings) { _ in }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        // Select the chart and KPI area of the dashboard window.
        drag(controller, view: view, from: CGPoint(x: 440, y: 254), to: CGPoint(x: 1140, y: 650))
        let model = try #require(controller.model)

        let red = RGBAColor(hex: "#FF4D3D")!
        let violet = RGBAColor(hex: "#7B5CFF")!
        let highlight = Annotation(
            shape: .rectangle(CGRect(x: 457, y: 261, width: 224, height: 104)),
            style: AnnotationStyle(color: RGBAColor(hex: "#FFC233")!, lineWidth: 4, cornerRadius: 14)
        )
        let one = Annotation(shape: .counter(center: CGPoint(x: 681, y: 261), number: 1), style: AnnotationStyle(color: violet, fontSize: 18))
        let arrow = Annotation(
            shape: .arrow(start: CGPoint(x: 640, y: 560), end: CGPoint(x: 1092, y: 446), control: CGPoint(x: 860, y: 590)),
            style: AnnotationStyle(color: red, lineWidth: 6)
        )
        let two = Annotation(shape: .counter(center: CGPoint(x: 1110, y: 410), number: 2), style: AnnotationStyle(color: violet, fontSize: 18))
        let pill = Annotation(
            shape: .text(origin: CGPoint(x: 466, y: 540), string: "Best month yet"),
            style: AnnotationStyle(color: red, fontSize: 22, textBackground: .pill)
        )
        let redact = Annotation(shape: .pixelate(CGRect(x: 902, y: 616, width: 140, height: 24)), style: AnnotationStyle(intensity: 6))
        for annotation in [highlight, redact, arrow, pill, one, two] { model.add(annotation, select: false) }
        model.tool = .arrow
        model.selection = [arrow.id]
        view.update()
        try await Task.sleep(for: .milliseconds(800))
        try save(render(view), "hero-overlay", jpeg: true)
        controller.cancel()
    }

    @Test func loupeCloseUp() async throws {
        let snapshot = try makeDesktopSnapshot()
        let settings = makeSettings()
        settings.showCrosshairGuides = true
        let controller = OverlayController(snapshots: [snapshot], windows: [], mode: .annotate, settings: settings) { _ in }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        view.updateHover(at: CGPoint(x: 880, y: 470))
        try await Task.sleep(for: .milliseconds(500))
        let full = try render(view)
        let crop = try #require(full.cropping(to: CGRect(x: 1360, y: 640, width: 1100, height: 760)))
        try save(crop, "loupe", jpeg: true)
        controller.cancel()
    }

    @Test func windowSnapping() async throws {
        let snapshot = try makeDesktopSnapshot()
        let frame = Self.dashboardFrame
        // WindowInfo frames are AppKit global (bottom-left origin).
        let appKitFrame = CGRect(x: frame.minX, y: Self.desktopSize.height - frame.maxY, width: frame.width, height: frame.height)
        let window = WindowInfo(id: 7, frame: appKitFrame, title: "Revenue", ownerName: "Analytics", ownerPID: 42, layer: 0)
        let controller = OverlayController(snapshots: [snapshot], windows: [window], mode: .pickWindow, settings: makeSettings()) { _ in }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        view.updateHover(at: CGPoint(x: 760, y: 700))
        try await Task.sleep(for: .milliseconds(500))
        try save(render(view), "window-snapping", jpeg: true)
        controller.cancel()
    }

    @Test func editorBeautify() async throws {
        let snapshot = try makeDesktopSnapshot()
        let crop = CGRect(x: 440, y: 254, width: 700, height: 396)
        var document = AnnotationDocument(baseImage: snapshot.image, scale: Self.scale, cropRect: crop).croppedToCropRect()
        document.annotations = [
            Annotation(
                shape: .arrow(start: CGPoint(x: 200, y: 306), end: CGPoint(x: 652, y: 192), control: CGPoint(x: 420, y: 336)),
                style: AnnotationStyle(color: RGBAColor(hex: "#FF4D3D")!, lineWidth: 6)
            ),
            Annotation(
                shape: .text(origin: CGPoint(x: 26, y: 286), string: "Best month yet"),
                style: AnnotationStyle(color: RGBAColor(hex: "#FF4D3D")!, fontSize: 22, textBackground: .pill)),
            Annotation(shape: .counter(center: CGPoint(x: 222, y: 30), number: 1), style: AnnotationStyle(color: RGBAColor(hex: "#7B5CFF")!, fontSize: 18)),
        ]
        document.beautify = BeautifyStyle(
            isEnabled: true, background: BeautifyPreset.all[2].background, padding: 72, cornerRadius: 14, shadowRadius: 30, shadowOpacity: 0.4, aspect: .auto)
        let services = EditorServices(copy: { _, _ in }, save: { _, _ in nil }, pin: { _, _ in }, recognizeText: { _ in })
        let editor = EditorWindowController(document: document, services: services, settings: makeSettings())
        let window = try #require(editor.window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(CGSize(width: 1280, height: 800))
        editor.scrollView.updateCanvasSize()
        editor.model.selection = [document.annotations[1].id]
        editor.viewModel.inspectorTab = .beautify
        window.contentView?.layoutSubtreeIfNeeded()
        editor.scrollView.zoomToFit()
        try await Task.sleep(for: .milliseconds(900))
        let content = try render(try #require(window.contentView))
        // The unified toolbar lives outside the content view; draw it with the editor's real toolbar symbols.
        let toolbarHeight: CGFloat = 52
        let visible = try #require(
            content.cropping(
                to: CGRect(x: 0, y: toolbarHeight * Self.scale, width: CGFloat(content.width), height: CGFloat(content.height) - toolbarHeight * Self.scale)))
        try save(
            windowChrome(
                visible, title: "Screenshot — Revenue", contentPointSize: CGSize(width: 1280, height: 800 - toolbarHeight), titleBarHeight: toolbarHeight,
                leadingSymbols: ["arrow.uturn.backward", "arrow.uturn.forward"],
                trailingSymbols: ["crop", "text.viewfinder", "pin", "square.and.arrow.up", "square.and.arrow.down", "doc.on.doc", "sidebar.right"]
            ),
            "editor", jpeg: false
        )
        window.close()
    }

    @Test func historyWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("marketing-history-\(UUID().uuidString)")
        let store = HistoryStore(directory: directory)
        let snapshot = try makeDesktopSnapshot()
        let renderer = AnnotationRenderer()
        let crops: [(CGRect, String)] = [
            (CGRect(x: 438, y: 236, width: 694, height: 404), "Analytics"),
            (Self.dashboardFrame, "Analytics"),
            (CGRect(x: 438, y: 640, width: 694, height: 190), "Analytics"),
            (CGRect(x: 280, y: 150, width: 300, height: 520), "Analytics"),
            (CGRect(x: 0, y: 0, width: 1440, height: 900), "Finder"),
            (CGRect(x: 438, y: 236, width: 230, height: 160), "Analytics"),
            (CGRect(x: 440, y: 380, width: 700, height: 220), "Analytics"),
            (CGRect(x: 860, y: 254, width: 280, height: 110), "Analytics"),
        ]
        for (index, (rect, app)) in crops.enumerated() {
            var document = AnnotationDocument(baseImage: snapshot.image, scale: Self.scale, cropRect: rect).croppedToCropRect()
            document.sourceApplication = app
            document.createdAt = Date().addingTimeInterval(Double(-index) * 3_700)
            if index % 2 == 0 {
                document.annotations = [
                    Annotation(shape: .arrow(start: CGPoint(x: 30, y: 30), end: CGPoint(x: rect.width * 0.5, y: rect.height * 0.45), control: nil))
                ]
            }
            let flattened = try #require(renderer.renderFlattened(document))
            store.add(document: document, flattened: flattened, savedFileURL: nil)
        }
        // Wait for thumbnails to be written in the background.
        for _ in 0..<60 where !crops.indices.allSatisfy({ FileManager.default.fileExists(atPath: store.thumbnailURL(for: store.items[$0].id).path) }) {
            try await Task.sleep(for: .milliseconds(100))
        }
        let controller = HistoryWindowController(
            store: store, actions: HistoryActions(copy: { _ in }, edit: { _ in }, pin: { _ in }, copyText: { _ in }, play: { _ in }))
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(CGSize(width: 940, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(3))
        let content = try render(try #require(window.contentView))
        let toolbarHeight: CGFloat = 52
        let visible = try #require(
            content.cropping(
                to: CGRect(x: 0, y: toolbarHeight * Self.scale, width: CGFloat(content.width), height: CGFloat(content.height) - toolbarHeight * Self.scale)))
        try save(
            windowChrome(
                visible, title: "Capture History", contentPointSize: CGSize(width: 940, height: 600 - toolbarHeight), titleBarHeight: toolbarHeight,
                trailingSymbols: ["doc.on.doc", "pencil.tip.crop.circle", "trash", "ellipsis.circle"], searchField: true
            ),
            "history", jpeg: false
        )
        window.close()
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func settingsPane() async throws {
        let settings = makeSettings()
        let host = NSHostingView(rootView: CapturePane(settings: settings).frame(width: 600).environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        let content = try render(host, background: NSColor(white: 0.13, alpha: 1))
        try save(windowChrome(content, title: "Capture", contentPointSize: size), "settings", jpeg: false)
    }

    // MARK: - Desktop scene

    static let dashboardFrame = CGRect(x: 280, y: 150, width: 880, height: 640)

    private func makeDesktopSnapshot() throws -> DisplaySnapshot {
        let size = Self.desktopSize
        let pixelWidth = Int(size.width * Self.scale), pixelHeight = Int(size.height * Self.scale)
        let ctx = try #require(
            CGContext(
                data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ))
        ctx.interpolationQuality = .high
        let wallpaperURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("marketing-wallpaper.png")
        let wallpaper = try #require(ImageEncoder.load(contentsOf: wallpaperURL)?.image)
        // Aspect-fill the wallpaper.
        let factor = max(CGFloat(pixelWidth) / CGFloat(wallpaper.width), CGFloat(pixelHeight) / CGFloat(wallpaper.height))
        let drawSize = CGSize(width: CGFloat(wallpaper.width) * factor, height: CGFloat(wallpaper.height) * factor)
        ctx.draw(
            wallpaper,
            in: CGRect(
                x: (CGFloat(pixelWidth) - drawSize.width) / 2, y: (CGFloat(pixelHeight) - drawSize.height) / 2, width: drawSize.width, height: drawSize.height))

        // Dashboard window, rendered from SwiftUI and composited with a window shadow.
        let renderer = ImageRenderer(
            content: DashboardWindow().frame(width: Self.dashboardFrame.width, height: Self.dashboardFrame.height).environment(\.colorScheme, .light))
        renderer.scale = Self.scale
        let window = try #require(renderer.cgImage)
        let frame = Self.dashboardFrame
        let pixelFrame = CGRect(
            x: frame.minX * Self.scale, y: (size.height - frame.maxY) * Self.scale,
            width: frame.width * Self.scale, height: frame.height * Self.scale
        )
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 70, color: CGColor(gray: 0, alpha: 0.55))
        ctx.addPath(CGPath(roundedRect: pixelFrame, cornerWidth: 24, cornerHeight: 24, transform: nil))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: pixelFrame, cornerWidth: 24, cornerHeight: 24, transform: nil))
        ctx.clip()
        ctx.draw(window, in: pixelFrame)
        ctx.restoreGState()

        // Menu bar.
        let menu = ImageRenderer(content: MenuBarMock().frame(width: size.width, height: 30))
        menu.scale = Self.scale
        if let bar = menu.cgImage {
            ctx.draw(bar, in: CGRect(x: 0, y: CGFloat(pixelHeight) - 30 * Self.scale, width: CGFloat(pixelWidth), height: 30 * Self.scale))
        }
        let image = try #require(ctx.makeImage())
        return DisplaySnapshot(displayID: 1, frame: CGRect(origin: .zero, size: size), scale: Self.scale, image: image)
    }

    // MARK: - Helpers

    private func makeSettings() -> AppSettings {
        let name = "Marketing-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = AppSettings(defaults: defaults)
        settings.lastTool = .arrow
        settings.dimOpacity = 0.45
        return settings
    }

    private func event(_ type: NSEvent.EventType, at point: CGPoint, in view: NSView) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    private func drag(_ controller: OverlayController, view: OverlayView, from start: CGPoint, to end: CGPoint) {
        controller.mouseDown(event(.leftMouseDown, at: start, in: view), at: start, in: view)
        for step in 1...6 {
            let t = CGFloat(step) / 6
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            controller.mouseDragged(event(.leftMouseDragged, at: point, in: view), at: point, in: view)
        }
        controller.mouseUp(event(.leftMouseUp, at: end, in: view), at: end, in: view)
    }

    /// Renders a view (including layer-only content) at 2×.
    private func render(_ view: NSView, background: NSColor? = nil) throws -> CGImage {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let size = view.bounds.size
        let width = Int(size.width * Self.scale), height = Int(size.height * Self.scale)
        let ctx = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ))
        if let background {
            ctx.setFillColor(background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.scaleBy(x: Self.scale, y: Self.scale)
        if view.isFlipped {
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        let layer = try #require(view.layer)
        layer.render(in: ctx)
        return try #require(ctx.makeImage())
    }

    /// Wraps window content in macOS window chrome (title bar, rounded corners, border and shadow).
    private func windowChrome(
        _ content: CGImage, title: String, contentPointSize: CGSize, titleBarHeight: CGFloat = 38,
        leadingSymbols: [String] = [], trailingSymbols: [String] = [], searchField: Bool = false
    ) throws -> CGImage {
        let titleBar = titleBarHeight
        let margin: CGFloat = 60
        let windowSize = CGSize(width: contentPointSize.width, height: contentPointSize.height + titleBar)
        let canvas = CGSize(width: windowSize.width + margin * 2, height: windowSize.height + margin * 2)
        let scale = Self.scale
        let ctx = try #require(
            CGContext(
                data: nil, width: Int(canvas.width * scale), height: Int(canvas.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        ctx.scaleBy(x: scale, y: scale)
        let frame = CGRect(x: margin, y: margin, width: windowSize.width, height: windowSize.height)
        let path = CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 50, color: CGColor(gray: 0, alpha: 0.5))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0.12, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.setFillColor(CGColor(gray: 0.16, alpha: 1))
        ctx.fill(CGRect(x: frame.minX, y: frame.maxY - titleBar, width: frame.width, height: titleBar))
        ctx.draw(content, in: CGRect(x: frame.minX, y: frame.minY, width: contentPointSize.width, height: contentPointSize.height))
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
        ctx.fill(CGRect(x: frame.minX, y: frame.maxY - titleBar - 0.5, width: frame.width, height: 0.5))
        // Traffic lights.
        for (index, hex) in ["#FF5F57", "#FEBC2E", "#28C840"].enumerated() {
            ctx.setFillColor(RGBAColor(hex: hex)!.cgColor)
            ctx.fillEllipse(in: CGRect(x: frame.minX + 18 + CGFloat(index) * 20, y: frame.maxY - titleBar / 2 - 6, width: 12, height: 12))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let unified = !leadingSymbols.isEmpty || !trailingSymbols.isEmpty
        let attributed = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: unified ? 15 : 13, weight: unified ? .bold : .semibold), .foregroundColor: NSColor(white: 0.88, alpha: 1),
            ])
        let textSize = attributed.size()
        let centerY = frame.maxY - titleBar / 2
        var titleX = frame.midX - textSize.width / 2
        func symbol(_ name: String, at x: CGFloat) {
            guard
                let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 15, weight: .regular).applying(.init(paletteColors: [NSColor(white: 0.82, alpha: 1)])))
            else { return }
            let size = image.size
            image.draw(in: CGRect(x: x - size.width / 2, y: centerY - size.height / 2, width: size.width, height: size.height))
        }
        if unified {
            var x = frame.minX + 92
            for name in leadingSymbols {
                symbol(name, at: x)
                x += 34
            }
            titleX = x + 4
            var trailing = frame.maxX - 22
            for name in trailingSymbols.reversed() {
                symbol(name, at: trailing)
                trailing -= 36
            }
            if searchField {
                let field = CGRect(x: trailing - 200, y: centerY - 13, width: 210, height: 26)
                ctx.addPath(CGPath(roundedRect: field, cornerWidth: 7, cornerHeight: 7, transform: nil))
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.08))
                ctx.fillPath()
                symbol("magnifyingglass", at: field.minX + 16)
                NSAttributedString(
                    string: "Search text in captures", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 0.55, alpha: 1)]
                )
                .draw(at: CGPoint(x: field.minX + 30, y: centerY - 8))
            }
        }
        attributed.draw(at: CGPoint(x: titleX, y: centerY - textSize.height / 2))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
        ctx.setLineWidth(1)
        ctx.strokePath()
        return try #require(ctx.makeImage())
    }

    /// Opaque scenes are saved as JPEG; window shots with transparent shadows as WebP (with alpha). Both are sized
    /// for the web at 2×.
    private func save(_ image: CGImage, _ name: String, jpeg: Bool) throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let format: ImageFormat = jpeg ? .jpeg : .webp
        let url = outputDirectory.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
        try ImageEncoder.write(image, to: url, format: format, pointScale: Self.scale, quality: jpeg ? 0.84 : 0.88)
    }
}

// MARK: - Mock content being captured

private struct MenuBarMock: View {
    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "apple.logo").font(.system(size: 14, weight: .semibold))
            Text("Analytics").font(.system(size: 13, weight: .bold))
            ForEach(["File", "Edit", "View", "Window", "Help"], id: \.self) { Text($0).font(.system(size: 13)) }
            Spacer()
            Image(systemName: "camera.viewfinder")
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Text("Wed 9:41").font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.22))
    }
}

private struct RevenuePoint: Identifiable {
    let id = UUID()
    let month: String
    let value: Double
}

private struct DashboardWindow: View {
    let points: [RevenuePoint] = zip(
        ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
        [62, 71, 68, 80, 77, 89, 94, 91, 103, 112, 108, 128]
    ).map { RevenuePoint(month: $0, value: $1) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(["#FF5F57", "#FEBC2E", "#28C840"], id: \.self) { hex in
                    Circle().fill(Color(nsColor: RGBAColor(hex: hex)!.nsColor)).frame(width: 12, height: 12)
                }
                Spacer()
                Text("Revenue").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(Color(white: 0.965))
            Divider()
            HStack(spacing: 0) {
                sidebar
                Divider()
                content
            }
        }
        .background(Color.white)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(["Overview", "Revenue", "Customers", "Products", "Reports", "Settings"].enumerated()), id: \.offset) { index, item in
                HStack(spacing: 10) {
                    Image(systemName: ["square.grid.2x2", "chart.line.uptrend.xyaxis", "person.2", "shippingbox", "doc.text", "gearshape"][index])
                        .frame(width: 18)
                    Text(item)
                    Spacer()
                }
                .font(.system(size: 13, weight: index == 1 ? .semibold : .regular))
                .foregroundStyle(index == 1 ? Color(nsColor: RGBAColor(hex: "#5B3DF5")!.nsColor) : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7).fill(index == 1 ? Color(nsColor: RGBAColor(hex: "#5B3DF5")!.nsColor).opacity(0.1) : .clear))
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 158)
        .background(Color(white: 0.975))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Revenue").font(.system(size: 24, weight: .bold))
                Spacer()
                Text("Last 12 months").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().stroke(Color.black.opacity(0.12)))
            }
            HStack(spacing: 12) {
                kpi("Revenue", "$128,430", "+24.1%", up: true)
                kpi("Customers", "18,204", "+8.3%", up: true)
                kpi("Churn", "1.9%", "−0.4%", up: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Monthly revenue (k$)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Chart(points) { point in
                    AreaMark(x: .value("Month", point.month), y: .value("Revenue", point.value))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(nsColor: RGBAColor(hex: "#7B5CFF")!.nsColor).opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                        )
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Month", point.month), y: .value("Revenue", point.value))
                        .foregroundStyle(Color(nsColor: RGBAColor(hex: "#5B3DF5")!.nsColor))
                        .lineStyle(StrokeStyle(lineWidth: 3))
                        .interpolationMethod(.catmullRom)
                }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 190)
            }
            VStack(spacing: 0) {
                ForEach(
                    Array(
                        [
                            ("Northwind Studio", "billing@northwind.example", "$4,820"), ("Blue Harbor Co.", "finance@blueharbor.example", "$3,115"),
                            ("Lumen Labs", "accounts@lumen.example", "$2,940"),
                        ].enumerated()), id: \.offset
                ) { _, row in
                    HStack {
                        Text(row.0).font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(row.1).font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(row.2).font(.system(size: 13, weight: .semibold).monospacedDigit()).frame(width: 70, alignment: .trailing)
                    }
                    .padding(.vertical, 9)
                    Divider()
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func kpi(_ title: String, _ value: String, _ change: String, up: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 22, weight: .bold).monospacedDigit())
            Text(change).font(.system(size: 12, weight: .semibold)).foregroundStyle(up ? Color.green : Color.red)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.97)))
    }
}
