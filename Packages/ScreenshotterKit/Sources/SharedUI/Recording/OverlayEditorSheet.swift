import AnnotationKit
import AppKit
import RecordingKit
import SettingsKit
import SwiftUI

/// Draws a video overlay with the screenshot annotation tools, on a frame of the recording.
@MainActor
final class OverlayEditorSheet: NSWindowController {
    private let annotationModel: AnnotationEditorModel
    private let scrollView: EditorScrollView
    private var overlay: VideoOverlay
    private let onDone: (VideoOverlay?) -> Void

    /// Tools that work on a moving picture.
    static let tools = Set(
        AnnotationTool.allCases.filter { tool in
            switch tool {
            case .blur, .pixelate, .magnifier: false
            default: true
            }
        })

    /// - Parameters:
    ///   - frame: the recording's frame at the overlay's start (recording pixels).
    ///   - onDone: called with the edited overlay, or nil when cancelled.
    init(overlay: VideoOverlay, frame: CGImage, pointsPerPixel: Double, settings: AppSettings, onDone: @escaping (VideoOverlay?) -> Void) {
        self.overlay = overlay
        self.onDone = onDone
        let document = AnnotationDocument(baseImage: frame, scale: CGFloat(1 / max(0.0001, pointsPerPixel)), annotations: overlay.annotations)
        annotationModel = AnnotationEditorModel(document: document, settings: settings, tool: overlay.annotations.isEmpty ? .arrow : .select)
        annotationModel.allowedTools = Self.tools
        annotationModel.snappingEnabled = true
        let canvas = AnnotationCanvasView(model: annotationModel, renderer: AnnotationRenderer(), mode: .editor)
        canvas.handlesCommandKeys = true
        canvas.setAccessibilityLabel(L("Overlay canvas"))
        scrollView = EditorScrollView(canvas: canvas)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = L("Overlay")
        window.minSize = CGSize(width: 640, height: 460)
        super.init(window: window)
        let root = OverlayEditorView(
            model: annotationModel, scrollView: scrollView, timing: overlay.start...overlay.end, isNew: overlay.annotations.isEmpty,
            onCancel: { [weak self] in self?.finish(save: false) }, onDone: { [weak self] in self?.finish(save: true) })
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(CGSize(width: 1000, height: 700))
        annotationModel.onChange = { [weak self] in self?.scrollView.updateCanvasSize() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func begin(on parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window)
        scrollView.updateCanvasSize()
        DispatchQueue.main.async { [weak self] in
            self?.scrollView.zoomToFit()
            self?.window?.makeFirstResponder(self?.scrollView.canvas)
        }
    }

    private func finish(save: Bool) {
        annotationModel.endTextEditing()
        if save {
            overlay.annotations = annotationModel.document.annotations.filter(OverlayRendering.isSupported)
            onDone(overlay)
        } else {
            onDone(nil)
        }
        if let window, let parent = window.sheetParent { parent.endSheet(window) }
    }
}

private struct OverlayEditorView: View {
    var model: AnnotationEditorModel
    let scrollView: EditorScrollView
    var timing: ClosedRange<Double>
    var isNew: Bool
    var onCancel: () -> Void
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ToolPaletteView(model: model, axis: .horizontal)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            if !model.displayedCapabilities.isEmpty {
                HStack {
                    StyleBarView(model: model)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            EditorCanvasRepresentable(scrollView: scrollView)
                .frame(minWidth: 400, minHeight: 300)
            Divider()
            HStack(spacing: 12) {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
                Text(LF("Shown from %@ to %@ — change the timing on the timeline", timecode(timing.lowerBound), timecode(timing.upperBound)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                // Return and Escape belong to text editing on the canvas, so the buttons use ⌘-shortcuts.
                Button(L("Cancel"), action: onCancel)
                    .keyboardShortcut(".", modifiers: .command)
                Button(isNew ? L("Add Overlay") : L("Done"), action: onDone)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.hasAnnotations && isNew)
                    .help(L("Saves the overlay (⌘Return)"))
            }
            .padding(12)
        }
    }
}
