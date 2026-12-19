import AVFoundation
import AVKit
import AnnotationKit
import AppKit
import ExportKit
import RecordingKit
import SettingsKit
import SwiftUI

/// The studio recording editor: preview, timeline (trim, cuts, zooms) and an inspector for frame, camera, pointer
/// and audio, with exports to MP4, GIF and ProRes.
@MainActor
public final class RecordingEditorWindowController: NSWindowController, NSWindowDelegate {
    public let projectURL: URL
    public var onClose: ((RecordingEditorWindowController) -> Void)?
    public var onExported: ((URL) -> Void)?
    private let model: RecordingEditorModel
    private let settings: AppSettings

    public init(projectURL: URL, settings: AppSettings = .shared) throws {
        self.projectURL = projectURL
        self.settings = settings
        model = RecordingEditorModel(project: try StudioProject.open(projectURL))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1240, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = model.title
        window.subtitle = L("Recording")
        window.representedURL = projectURL
        window.minSize = CGSize(width: 900, height: 620)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        super.init(window: window)
        let view = RecordingEditorView(model: model, settings: settings) { [weak self] in self?.presentExport() }
        let hosting = NSHostingController(rootView: view)
        hosting.sceneBridgingOptions = [.toolbars, .title]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(CGSize(width: 1240, height: 820))
        window.center()
        window.setFrameAutosaveName("RecordingEditorWindow")
        window.delegate = self
        model.undoManager = window.undoManager
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The editor's state, for UI tests.
    var modelForTesting: RecordingEditorModel { model }

    public func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        model.tearDown()
        onClose?(self)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.exportProgress != nil else { return true }
        let alert = NSAlert()
        alert.messageText = L("Stop the export?")
        alert.informativeText = L("Closing the editor cancels the export in progress.")
        alert.addButton(withTitle: L("Stop Export"))
        alert.addButton(withTitle: L("Keep Exporting"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        model.cancelExport()
        return true
    }

    /// Asks where to save, then exports with the options chosen in the export popover.
    private func presentExport() {
        guard let window else { return }
        let options = model.exportOptions
        let panel = NSSavePanel()
        panel.allowedContentTypes = [options.format.utType]
        panel.canCreateDirectories = true
        panel.directoryURL = settings.values.saveDirectoryURL
        panel.nameFieldStringValue = model.title + "." + options.format.fileExtension
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.model.export(options: options, to: url) { [weak self] exported in
                self?.onExported?(exported)
                NSWorkspace.shared.activateFileViewerSelecting([exported])
            }
        }
    }
}

// MARK: - Root view

private struct RecordingEditorView: View {
    @Bindable var model: RecordingEditorModel
    @Bindable var settings: AppSettings
    var onExport: () -> Void
    @State private var showsExportOptions = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    PreviewPlayer(player: model.player)
                    if let error = model.errorMessage {
                        ContentUnavailableView(L("No Preview"), systemImage: "film", description: Text(error))
                            .foregroundStyle(.white)
                    }
                }
                .frame(minHeight: 300)
                Divider()
                TransportBar(model: model)
                Divider()
                TimelineView(model: model)
                    .frame(height: 150)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            RecordingInspector(model: model)
                .frame(width: 300)
        }
        .overlay(alignment: .bottom) {
            if let progress = model.exportProgress {
                ExportProgressBanner(progress: progress) { model.cancelExport() }
                    .padding(.bottom, 180)
            } else if let message = model.exportMessage {
                Text(message)
                    .font(.callout)
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, 180)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.undoManager?.undo()
                } label: {
                    Label(L("Undo"), systemImage: "arrow.uturn.backward")
                }
                .disabled(model.undoManager?.canUndo != true)
                Button {
                    showsExportOptions = true
                } label: {
                    Label(L("Export…"), systemImage: "square.and.arrow.up")
                }
                .disabled(model.exportProgress != nil)
                .help(L("Export the edited recording"))
                .popover(isPresented: $showsExportOptions, arrowEdge: .bottom) {
                    ExportOptionsView(model: model) {
                        showsExportOptions = false
                        onExport()
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            model.togglePlayback()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            model.step(frames: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            model.step(frames: 1)
            return .handled
        }
        .onDeleteCommand {
            if model.selection != nil { model.cutSelection() } else { model.deleteSelectedZoom() }
        }
    }
}

private struct PreviewPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.setAccessibilityLabel(L("Recording preview"))
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}

private struct ExportProgressBanner: View {
    var progress: Double
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: progress).frame(width: 220)
            Text(LF("Exporting… %lld%%", Int(progress * 100)))
                .font(.callout.monospacedDigit())
            Button(L("Cancel"), action: onCancel)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 8)
    }
}

// MARK: - Transport

private struct TransportBar: View {
    @Bindable var model: RecordingEditorModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.togglePlayback()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help(model.isPlaying ? L("Pause (Space)") : L("Play (Space)"))
            Text(verbatim: "\(Self.format(editedTime)) / \(Self.format(model.editedDuration))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                model.addZoom()
            } label: {
                Label(L("Add Zoom"), systemImage: "plus.magnifyingglass")
            }
            .help(L("Zoom in at the playhead"))
            Button {
                model.cutSelection()
            } label: {
                Label(L("Cut Selection"), systemImage: "scissors")
            }
            .disabled(model.selection == nil)
            .help(L("Remove the part selected on the timeline (Delete)"))
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var editedTime: Double {
        var total = 0.0
        for range in model.keptRanges {
            if model.playhead >= range.upperBound {
                total += range.upperBound - range.lowerBound
            } else if model.playhead >= range.lowerBound {
                total += model.playhead - range.lowerBound
            }
        }
        return total
    }

    static func format(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        return String(format: "%d:%04.1f", minutes, total - Double(minutes * 60))
    }
}

// MARK: - Timeline

private struct TimelineView: View {
    @Bindable var model: RecordingEditorModel
    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let duration = max(0.01, model.duration)
            let x = { (time: Double) -> CGFloat in CGFloat(time / duration) * width }
            let time = { (position: CGFloat) -> Double in min(duration, max(0, Double(position / max(1, width)) * duration)) }
            VStack(alignment: .leading, spacing: 6) {
                ruler(width: width, duration: duration)
                    .frame(height: 16)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in model.seek(toSource: time(value.location.x)) })
                clipTrack(width: width, x: x, time: time)
                    .frame(height: 64)
                zoomTrack(width: width, x: x, time: time)
                    .frame(height: 30)
            }
            .overlay(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 2, height: geometry.size.height)
                    .offset(x: x(model.playhead) - 1)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Timeline"))
    }

    private func ruler(width: CGFloat, duration: Double) -> some View {
        let step = Self.tickStep(duration: duration, width: width)
        return Canvas { context, size in
            var t = 0.0
            while t <= duration {
                let position = CGFloat(t / duration) * size.width
                context.fill(Path(CGRect(x: position, y: size.height - 5, width: 1, height: 5)), with: .color(.secondary))
                context.draw(
                    Text(TransportBar.format(t).replacingOccurrences(of: ".0", with: "")).font(.system(size: 9)).foregroundStyle(.secondary),
                    at: CGPoint(x: position + 3, y: 5), anchor: .leading)
                t += step
            }
        }
    }

    private static func tickStep(duration: Double, width: CGFloat) -> Double {
        let target = duration / Double(max(1, width / 90))
        return [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300].first { $0 >= target } ?? 600
    }

    private func clipTrack(width: CGFloat, x: @escaping (Double) -> CGFloat, time: @escaping (CGFloat) -> Double) -> some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width / CGFloat(max(1, model.thumbnails.count)), height: 64)
                        .clipped()
                }
            }
            .frame(width: width, height: 64, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            if !model.waveform.isEmpty {
                Canvas { context, size in
                    let barWidth = size.width / CGFloat(model.waveform.count)
                    for (index, peak) in model.waveform.enumerated() {
                        let height = CGFloat(peak) * 20
                        context.fill(
                            Path(CGRect(x: CGFloat(index) * barWidth, y: size.height - height, width: max(1, barWidth - 0.5), height: height)),
                            with: .color(.white.opacity(0.75)))
                    }
                }
                .frame(width: width, height: 64)
                .allowsHitTesting(false)
            }
            // Dim what is trimmed or cut.
            let trimEnd = model.edit.trimEnd ?? model.duration
            dimmed(from: 0, to: model.edit.trimStart, x: x)
            dimmed(from: trimEnd, to: model.duration, x: x)
            ForEach(model.edit.cuts, id: \.lowerBound) { cut in
                ZStack {
                    dimmed(from: cut.lowerBound, to: cut.upperBound, x: x, offset: false)
                    Button {
                        model.restoreCut(cut)
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .help(L("Restore this part"))
                }
                .frame(width: max(2, x(cut.upperBound) - x(cut.lowerBound)), height: 64)
                .offset(x: x(cut.lowerBound))
            }
            if let selection = model.selection {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .frame(width: max(2, x(selection.upperBound) - x(selection.lowerBound)), height: 64)
                    .offset(x: x(selection.lowerBound))
                    .allowsHitTesting(false)
            }
            trimHandle(at: model.edit.trimStart, x: x, time: time, isStart: true)
            trimHandle(at: trimEnd, x: x, time: time, isStart: false)
        }
        .coordinateSpace(name: "clip")
        .frame(width: width, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let start = dragStart ?? time(value.startLocation.x)
                    dragStart = start
                    let current = time(value.location.x)
                    if abs(value.translation.width) > 3 {
                        model.selection = min(start, current)...max(start, current)
                    }
                }
                .onEnded { value in
                    if abs(value.translation.width) <= 3 {
                        model.selection = nil
                        model.seek(toSource: time(value.location.x))
                    }
                    dragStart = nil
                }
        )
    }

    private func dimmed(from start: Double, to end: Double, x: (Double) -> CGFloat, offset: Bool = true) -> some View {
        Rectangle()
            .fill(Color.black.opacity(0.6))
            .frame(width: max(0, x(end) - x(start)), height: 64)
            .offset(x: offset ? x(start) : 0)
            .allowsHitTesting(false)
    }

    private func trimHandle(at value: Double, x: @escaping (Double) -> CGFloat, time: @escaping (CGFloat) -> Double, isStart: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.yellow)
            .frame(width: 8, height: 64)
            .overlay(
                Capsule()
                    .fill(Color.black.opacity(0.5))
                    .frame(width: 2, height: 18)
            )
            .offset(x: isStart ? x(value) : x(value) - 8)
            .gesture(
                DragGesture(coordinateSpace: .named("clip"))
                    .onChanged { drag in
                        let t = time(drag.location.x)
                        if isStart { model.setTrim(start: t) } else { model.setTrim(end: t) }
                    }
            )
            .help(isStart ? L("Drag to trim the start") : L("Drag to trim the end"))
            .accessibilityLabel(isStart ? L("Trim start") : L("Trim end"))
    }

    private func zoomTrack(width: CGFloat, x: @escaping (Double) -> CGFloat, time: @escaping (CGFloat) -> Double) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(0.06))
                .frame(width: width, height: 30)
                .onTapGesture { model.selectedZoomID = nil }
            if model.edit.zoomSegments.isEmpty {
                Text(L("No zooms — click Add Zoom or Suggest Zooms in the inspector"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
                    .frame(height: 30)
                    .allowsHitTesting(false)
            }
            ForEach(model.edit.zoomSegments) { segment in
                ZoomBlock(model: model, segment: segment, x: x, time: time)
            }
        }
        .coordinateSpace(name: "timeline")
        .frame(width: width, height: 30, alignment: .leading)
    }
}

private struct ZoomBlock: View {
    @Bindable var model: RecordingEditorModel
    var segment: ZoomSegment
    var x: (Double) -> CGFloat
    var time: (CGFloat) -> Double
    @State private var original: ZoomSegment?

    var body: some View {
        let isSelected = model.selectedZoomID == segment.id
        let blockWidth = max(14, x(segment.end) - x(segment.start))
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor.opacity(isSelected ? 0.9 : 0.55))
            Text(String(format: "%.1f×", segment.scale))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
            HStack {
                edgeHandle(isStart: true)
                Spacer(minLength: 0)
                edgeHandle(isStart: false)
            }
        }
        .frame(width: blockWidth, height: 26)
        .offset(x: x(segment.start), y: 2)
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("timeline"))
                .onChanged { drag in
                    let base = original ?? segment
                    original = base
                    let delta = time(drag.translation.width + x(0)) - time(x(0))
                    model.updateZoom(segment.id) { zoom in
                        zoom.start = base.start + delta
                        zoom.end = base.end + delta
                    }
                }
                .onEnded { _ in original = nil }
        )
        .onTapGesture { model.selectedZoomID = segment.id }
        .help(L("Drag to move; drag the edges to change the length"))
        .accessibilityLabel(LF("Zoom %@", String(format: "%.1f×", segment.scale)))
    }

    private func edgeHandle(isStart: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: 7)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(coordinateSpace: .named("timeline"))
                    .onChanged { drag in
                        let t = time(drag.location.x)
                        model.updateZoom(segment.id) { zoom in
                            if isStart { zoom.start = min(t, zoom.end - 0.5) } else { zoom.end = max(t, zoom.start + 0.5) }
                        }
                    }
            )
    }
}

// MARK: - Export options

private struct ExportOptionsView: View {
    @Bindable var model: RecordingEditorModel
    var onExport: () -> Void

    private enum Choice: String, CaseIterable, Identifiable {
        case h264, hevc, gif, proRes
        var id: String { rawValue }
    }

    var body: some View {
        let choice = Binding<Choice>(
            get: {
                switch model.exportOptions.format {
                case .mp4(.h264): .h264
                case .mp4(.hevc): .hevc
                case .gif: .gif
                case .proRes4444: .proRes
                }
            },
            set: { value in
                switch value {
                case .h264: model.exportOptions.format = .mp4(.h264)
                case .hevc: model.exportOptions.format = .mp4(.hevc)
                case .gif: model.exportOptions.format = .gif
                case .proRes: model.exportOptions.format = .proRes4444
                }
            })
        Form {
            Picker(L("Format"), selection: choice) {
                Text(L("MP4 (H.264) — plays everywhere")).tag(Choice.h264)
                Text(L("MP4 (HEVC) — smaller files")).tag(Choice.hevc)
                Text(L("GIF — for docs and chats")).tag(Choice.gif)
                Text(L("ProRes 4444 — for video editors, keeps transparency")).tag(Choice.proRes)
            }
            if model.exportOptions.format == .gif {
                Picker(L("Frame rate"), selection: $model.exportOptions.gifFrameRate) {
                    ForEach([10, 15, 20, 24], id: \.self) { Text(LF("%lld fps", $0)).tag($0) }
                }
                Picker(L("Width"), selection: $model.exportOptions.gifMaximumWidth) {
                    ForEach([480, 640, 800, 960, 1280], id: \.self) { Text(LF("%lld px", $0)).tag($0) }
                }
                Toggle(L("Smooth gradients (dithering)"), isOn: $model.exportOptions.gifDithering)
            } else {
                Picker(L("Size"), selection: $model.exportOptions.sizePreset) {
                    ForEach(VideoSizePreset.allCases, id: \.self) { preset in
                        let size = model.exportSize(for: preset)
                        Text(verbatim: "\(preset.title) — \(Int(size.width)) × \(Int(size.height))").tag(preset)
                    }
                }
                if case .mp4 = model.exportOptions.format {
                    Picker(L("Quality"), selection: $model.exportOptions.quality) {
                        ForEach(RecordingQuality.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if model.exportOptions.format == .proRes4444, model.edit.frame.background != .transparent {
                    Text(L("Choose the transparent background in the inspector to export with transparency."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(L("Export…"), action: onExport)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}
