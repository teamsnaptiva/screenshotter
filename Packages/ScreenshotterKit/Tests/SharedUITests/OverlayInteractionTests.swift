import AnnotationKit
import AppKit
import CaptureKit
import Foundation
import ImageIO
import SettingsKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import SharedUI

/// Drives the capture overlay and editor with synthetic events, verifies the resulting documents and writes
/// screenshots of the UI to `UI_SNAPSHOT_DIR` (when set) for visual review.
@MainActor
@Suite("Overlay & editor UI", .serialized)
struct OverlayInteractionTests {
    let pointSize = CGSize(width: 900, height: 560)
    let scale: CGFloat = 2

    func makeSettings() -> AppSettings {
        let name = "SharedUITests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = AppSettings(defaults: defaults)
        settings.lastTool = .arrow
        return settings
    }

    func makeSnapshot() -> DisplaySnapshot {
        let width = Int(pointSize.width * scale), height = Int(pointSize.height * scale)
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        // A fake desktop with a "window".
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                CGColor(srgbRed: 0.35, green: 0.45, blue: 0.85, alpha: 1), CGColor(srgbRed: 0.75, green: 0.4, blue: 0.7, alpha: 1),
            ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        ctx.setFillColor(CGColor(gray: 0.98, alpha: 1))
        ctx.fill(CGRect(x: 240, y: 200, width: 1100, height: 700))
        ctx.setFillColor(CGColor(gray: 0.88, alpha: 1))
        ctx.fill(CGRect(x: 240, y: 840, width: 1100, height: 60))
        for row in 0..<8 {
            ctx.setFillColor(CGColor(gray: 0.7, alpha: 1))
            ctx.fill(CGRect(x: 300, y: 760 - row * 60, width: 300 + (row * 97) % 500, height: 18))
        }
        return DisplaySnapshot(displayID: 1, frame: CGRect(origin: .zero, size: pointSize), scale: scale, image: ctx.makeImage()!)
    }

    func event(_ type: NSEvent.EventType, at point: CGPoint, in view: NSView, modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        let window = view.window!
        let location = view.convert(point, to: nil)
        return NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
        )!
    }

    func drag(_ controller: OverlayController, view: OverlayView, from start: CGPoint, to end: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        controller.mouseDown(event(.leftMouseDown, at: start, in: view, modifiers: modifiers), at: start, in: view)
        let steps = 6
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            controller.mouseDragged(event(.leftMouseDragged, at: point, in: view, modifiers: modifiers), at: point, in: view)
        }
        controller.mouseUp(event(.leftMouseUp, at: end, in: view, modifiers: modifiers), at: end, in: view)
    }

    @Test func selectAnnotateAndCopy() async throws {
        let settings = makeSettings()
        var result: OverlayResult?
        let controller = OverlayController(snapshots: [makeSnapshot()], windows: [], mode: .annotate, settings: settings) { result = $0 }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))

        drag(controller, view: view, from: CGPoint(x: 100, y: 80), to: CGPoint(x: 700, y: 460))
        #expect(controller.phase == .selected)
        #expect(controller.selection == CGRect(x: 100, y: 80, width: 600, height: 380))
        let model = try #require(controller.model)
        #expect(model.tool == .arrow)

        // Draw an arrow, a rectangle and a counter inside the selection.
        drag(controller, view: view, from: CGPoint(x: 160, y: 380), to: CGPoint(x: 360, y: 220))
        model.tool = .rectangle
        drag(controller, view: view, from: CGPoint(x: 380, y: 160), to: CGPoint(x: 620, y: 300))
        model.tool = .counter
        drag(controller, view: view, from: CGPoint(x: 400, y: 180), to: CGPoint(x: 400, y: 180))
        model.tool = .text
        drag(controller, view: view, from: CGPoint(x: 200, y: 140), to: CGPoint(x: 200, y: 140))
        model.updateEditingText("Click here")
        model.endTextEditing()
        #expect(model.document.annotations.map(\.kind) == [.arrow, .rectangle, .counter, .text])
        #expect(model.canUndo)

        // Undo removes the text, redo restores it.
        model.undo()
        #expect(model.document.annotations.count == 3)
        model.redo()
        #expect(model.document.annotations.count == 4)

        // Resize the selection from its bottom-right handle; annotations stay in place.
        drag(controller, view: view, from: CGPoint(x: 700, y: 460), to: CGPoint(x: 760, y: 500))
        #expect(controller.selection == CGRect(x: 100, y: 80, width: 660, height: 420))

        model.tool = .arrow
        model.selection = [model.document.annotations[0].id]
        view.update()
        try await Task.sleep(for: .milliseconds(400))
        try writeUISnapshot(of: view, named: "overlay-annotate")

        controller.perform(.copy)
        try await Task.sleep(for: .milliseconds(100))
        guard case .finished(let document, let action, let region)? = result else {
            Issue.record("Overlay did not finish")
            return
        }
        #expect(action == .copy)
        #expect(region.rect == CGRect(x: 100, y: 80, width: 660, height: 420))
        let flattened = try #require(AnnotationRenderer().renderFlattened(document))
        #expect(flattened.width == 1320 && flattened.height == 840)
        try writePNG(flattened, named: "overlay-output")
    }

    @Test func clickWithoutDragSelectsWholeScreen() throws {
        let controller = OverlayController(snapshots: [makeSnapshot()], windows: [], mode: .annotate, settings: makeSettings()) { _ in }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        drag(controller, view: view, from: CGPoint(x: 300, y: 300), to: CGPoint(x: 300, y: 300))
        #expect(controller.selection == CGRect(origin: .zero, size: pointSize))
        controller.cancel()
    }

    @Test func clickSnapsToHoveredWindow() throws {
        let window = WindowInfo(id: 9, frame: CGRect(x: 120, y: 110, width: 550, height: 350), title: "Docs", ownerName: "Safari", ownerPID: 1, layer: 0)
        let settings = makeSettings()
        settings.highlightWindowsInAreaMode = true
        let controller = OverlayController(snapshots: [makeSnapshot()], windows: [window], mode: .annotate, settings: settings) { _ in }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        view.updateHover(at: CGPoint(x: 300, y: 300))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        try writeUISnapshot(of: view, named: "overlay-window-hover")
        drag(controller, view: view, from: CGPoint(x: 300, y: 300), to: CGPoint(x: 300, y: 300))
        // AppKit y-up frame converts to local top-left coordinates: y = 560 - (110 + 350) = 100.
        #expect(controller.selection == CGRect(x: 120, y: 100, width: 550, height: 350))
        controller.cancel()
    }

    @Test func areaModeIgnoresWindowsByDefaultAndSpaceSwitchesModes() async throws {
        let window = WindowInfo(id: 9, frame: CGRect(x: 120, y: 110, width: 550, height: 350), title: "Docs", ownerName: "Safari", ownerPID: 1, layer: 0)
        var result: OverlayResult?
        let controller = OverlayController(snapshots: [makeSnapshot()], windows: [window], mode: .annotate, settings: makeSettings()) { result = $0 }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        // Area mode: hovering a window does not highlight it.
        #expect(controller.hoveredWindow(at: CGPoint(x: 300, y: 300), on: controller.snapshots[0]) == nil)
        // Space switches to window mode, where the window is detected and a click picks it.
        let space = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, characters: " ",
            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
        controller.keyDown(space, in: view)
        #expect(controller.mode == .pickWindow)
        #expect(controller.hoveredWindow(at: CGPoint(x: 300, y: 300), on: controller.snapshots[0]) != nil)
        // A click that moves a few points (common on trackpads) still picks the window.
        drag(controller, view: view, from: CGPoint(x: 300, y: 300), to: CGPoint(x: 309, y: 305))
        try await Task.sleep(for: .milliseconds(100))
        guard case .window(let picked)? = result else {
            Issue.record("expected a window result")
            return
        }
        #expect(picked.id == 9)
    }

    @Test func pickRegionReturnsImmediately() async throws {
        var result: OverlayResult?
        let controller = OverlayController(snapshots: [makeSnapshot()], windows: [], mode: .pickRegion(purpose: .recognizeText), settings: makeSettings()) {
            result = $0
        }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        drag(controller, view: view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 210, y: 110))
        try await Task.sleep(for: .milliseconds(100))
        guard case .region(_, let rect)? = result else {
            Issue.record("Expected a region result")
            return
        }
        #expect(rect == CGRect(x: 10, y: 10, width: 200, height: 100))
    }

    @Test func loupeCopiesHexOrRGB() throws {
        let snapshot = makeSnapshot()
        let controller = OverlayController(snapshots: [snapshot], windows: [], mode: .annotate, settings: makeSettings()) { _ in }
        let pasteboard = NSPasteboard.withUniqueName()
        controller.colorPasteboard = pasteboard
        defer {
            controller.cancel()
            pasteboard.releaseGlobally()
        }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        let point = CGPoint(x: 100, y: 100)
        let color = try #require(PixelSampler.color(in: snapshot.image, atPixel: CGPoint(x: point.x * scale, y: point.y * scale)))
        func pressC(_ flags: NSEvent.ModifierFlags) {
            let key = flags.contains(.shift) ? "C" : "c"
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: view.window!.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 8)!
            controller.keyDown(event, in: view)
        }

        view.updateHover(at: point)
        pressC(.command)
        #expect(pasteboard.string(forType: .string) == nil)
        pressC([])
        #expect(pasteboard.string(forType: .string) == color.hexString)
        pressC(.shift)
        #expect(pasteboard.string(forType: .string) == color.rgbString)
        #expect(controller.phase == .hovering)

        controller.mouseDown(event(.leftMouseDown, at: point, in: view), at: point, in: view)
        pressC([])
        #expect(pasteboard.string(forType: .string) == color.hexString)
        pressC(.shift)
        #expect(pasteboard.string(forType: .string) == color.rgbString)
        #expect(controller.phase == .selecting(start: point))

        view.clearHover()
        let count = pasteboard.changeCount
        pressC([])
        pressC(.shift)
        #expect(pasteboard.changeCount == count)
    }

    @Test func keyboardShortcutsInOverlay() async throws {
        var result: OverlayResult?
        let controller = OverlayController(snapshots: [makeSnapshot()], windows: [], mode: .annotate, settings: makeSettings()) { result = $0 }
        controller.prepareWindows()
        let view = try #require(controller.view(for: 1))
        drag(controller, view: view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 300))
        // Arrow keys nudge the selection by one pixel (half a point at 2×).
        let right = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
        controller.keyDown(right, in: view)
        #expect(controller.selection.minX == 100.5)
        // R switches to the rectangle tool.
        let r = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, characters: "r",
            charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
        controller.keyDown(r, in: view)
        #expect(controller.model?.tool == .rectangle)
        // ⌘S finishes with save.
        let save = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, characters: "s",
            charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!
        controller.keyDown(save, in: view)
        try await Task.sleep(for: .milliseconds(100))
        guard case .finished(_, let action, _)? = result else {
            Issue.record("Expected a finished result")
            return
        }
        #expect(action == .save)
    }

    @Test func editorRendersAndEdits() throws {
        let settings = makeSettings()
        var document = AnnotationDocument(baseImage: makeSnapshot().image, scale: 2, cropRect: CGRect(x: 100, y: 80, width: 600, height: 380))
            .croppedToCropRect()
        document.annotations = [
            Annotation(
                shape: .arrow(start: CGPoint(x: 60, y: 300), end: CGPoint(x: 260, y: 140), control: nil), style: AnnotationStyle(color: .red, lineWidth: 5)),
            Annotation(
                shape: .text(origin: CGPoint(x: 300, y: 60), string: "New feature"), style: AnnotationStyle(color: .blue, fontSize: 26, textBackground: .pill)),
        ]
        document.beautify = BeautifyStyle(
            isEnabled: true, background: BeautifyPreset.all[2].background, padding: 56, cornerRadius: 12, shadowRadius: 24, shadowOpacity: 0.35, aspect: .auto)
        let services = EditorServices(copy: { _, _ in }, save: { _, _ in nil }, pin: { _, _ in }, recognizeText: { _ in })
        let editor = EditorWindowController(document: document, services: services, settings: settings)
        let window = try #require(editor.window)
        window.setContentSize(CGSize(width: 1180, height: 760))
        editor.scrollView.updateCanvasSize()
        editor.model.selection = [document.annotations[1].id]
        editor.viewModel.inspectorTab = .beautify
        window.contentView?.layoutSubtreeIfNeeded()
        editor.scrollView.zoomToFit()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        try writeUISnapshot(of: try #require(window.contentView), named: "editor")

        // Style inspector for a selected text annotation must fit the panel width.
        editor.viewModel.inspectorTab = .style
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        try writeUISnapshot(of: try #require(window.contentView), named: "editor-style")
        let contentWidth = try #require(window.contentView).bounds.width
        #expect(contentWidth == 1180)

        // Cropping through the editor API.
        editor.beginCrop()
        #expect(editor.viewModel.isCropping)
        editor.setCropAspect(1)
        editor.applyCrop()
        #expect(abs(editor.model.document.cropRect.width - editor.model.document.cropRect.height) < 1)
        editor.model.undo()
        #expect(editor.model.document.cropRect == editor.model.document.imageBounds)
        window.close()
    }

    @Test func changingCounterLabelsPreservesStepNumbers() throws {
        let services = EditorServices(copy: { _, _ in }, save: { _, _ in nil }, pin: { _, _ in }, recognizeText: { _ in })
        let editor = EditorWindowController(
            document: AnnotationDocument(baseImage: makeSnapshot().image, scale: 2), services: services, settings: makeSettings())
        defer { editor.window?.close() }
        let model = editor.model
        model.tool = .counter
        model.updateStyle { $0.counterNumbering = .uppercase }
        for point in [CGPoint(x: 60, y: 60), CGPoint(x: 160, y: 60)] {
            model.mouseDown(at: point, modifiers: [], clickCount: 1, tolerance: 4)
            model.mouseUp(at: point, modifiers: [])
        }
        let second = try #require(model.document.annotations.last)
        #expect(second.shape == .counter(center: CGPoint(x: 160, y: 60), number: 2))
        #expect(second.style.counterNumbering == .uppercase)
        model.selection = [second.id]
        model.updateStyle { $0.counterNumbering = .roman }
        #expect(model.singleSelection?.shape == second.shape)
        #expect(model.singleSelection?.style.counterNumbering == .roman)
        #expect(model.document.annotations.first?.style.counterNumbering == .uppercase)
        #expect(model.document.nextCounterNumber == 3)

        let inspector = InspectorView(controller: editor, viewModel: editor.viewModel).frame(width: InspectorView.width, height: 650)
        try writeUISnapshot(of: NSHostingViewSized(inspector), named: "editor-counter")
        try writeUISnapshot(of: NSHostingViewSized(StyleBarView(model: model)), named: "toolbar-counter")
        model.undo()
        #expect(model.singleSelection == second)
    }

    @Test func stampPickerOffersCalloutsInFullRows() throws {
        let stamps = StyleBarView.stamps
        #expect(Set(stamps).count == stamps.count)
        #expect(stamps.count.isMultiple(of: 6))
        let target = try #require(stamps.first { $0 == "🎯" })
        let settings = makeSettings()
        let services = EditorServices(copy: { _, _ in }, save: { _, _ in nil }, pin: { _, _ in }, recognizeText: { _ in })
        let editor = EditorWindowController(document: AnnotationDocument(baseImage: makeSnapshot().image, scale: 2), services: services, settings: settings)
        defer { editor.window?.close() }
        let model = editor.model
        model.tool = .stamp
        let point = CGPoint(x: 160, y: 120)
        model.setStampSymbol(target)
        model.mouseDown(at: point, modifiers: [], clickCount: 1, tolerance: 4)
        model.mouseUp(at: point, modifiers: [])
        #expect(model.document.annotations.first?.shape == .stamp(center: point, symbol: target))

        let inspector = InspectorView(controller: editor, viewModel: editor.viewModel).frame(width: InspectorView.width, height: 560)
        try writeUISnapshot(of: NSHostingViewSized(inspector), named: "editor-stamps")
    }

    @Test func toolbarsAndSettingsRender() throws {
        let settings = makeSettings()
        let model = AnnotationEditorModel(document: AnnotationDocument(baseImage: makeSnapshot().image, scale: 2), settings: settings, tool: .arrow)
        try writeUISnapshot(of: NSHostingViewSized(ToolPaletteView(model: model, axis: .horizontal)), named: "toolbar-tools")
        try writeUISnapshot(of: NSHostingViewSized(StyleBarView(model: model)), named: "toolbar-style")
        try writeUISnapshot(of: NSHostingViewSized(CaptureModePreview()), named: "hud-all-in-one")
        for (name, view) in [
            ("settings-general", AnyView(GeneralPane(settings: settings, onAppStateChange: {}).frame(width: 560))),
            ("settings-capture", AnyView(CapturePane(settings: settings).frame(width: 560))),
            ("settings-after", AnyView(AfterCapturePane(settings: settings).frame(width: 560))),
            ("settings-output", AnyView(OutputPane(settings: settings).frame(width: 560))),
            ("settings-annotations", AnyView(AnnotationsPane(settings: settings).frame(width: 560))),
        ] {
            try writeUISnapshot(of: NSHostingViewSized(view), named: name)
        }
    }

    // MARK: - Snapshot output

    private var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["UI_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func writeUISnapshot(of view: NSView, named name: String) throws {
        guard let directory = outputDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // cacheDisplay ignores layer-only content (the overlay's frozen image and dimming), so composite the layer tree.
        if let layer = view.layer, let cg = rep.cgImage {
            let width = cg.width, height = cg.height
            let ctx = try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ))
            ctx.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
            if view.isFlipped {
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
            }
            layer.render(in: ctx)
            try writePNG(try #require(ctx.makeImage()), named: name)
        } else if let cg = rep.cgImage {
            try writePNG(cg, named: name)
        }
    }

    private func writePNG(_ image: CGImage, named name: String) throws {
        guard let directory = outputDirectory else { return }
        let url = directory.appendingPathComponent("\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// Hosting view sized to its SwiftUI content, inside an offscreen window so it lays out.
@MainActor
private func NSHostingViewSized<Content: View>(_ content: Content) -> NSView {
    let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
    let size = host.fittingSize
    host.frame = CGRect(origin: .zero, size: CGSize(width: max(size.width, 10), height: max(size.height, 10)))
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    return host
}

/// The all-in-one HUD content rendered standalone.
private struct CaptureModePreview: View {
    var body: some View {
        CaptureModeHUD.previewContent()
    }
}
