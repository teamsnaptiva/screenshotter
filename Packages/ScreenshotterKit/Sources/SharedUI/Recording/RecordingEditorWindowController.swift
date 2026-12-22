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
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = model.title
        window.subtitle = L("Recording")
        window.representedURL = projectURL
        window.minSize = CGSize(width: 960, height: 680)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        super.init(window: window)
        let view = RecordingEditorView(model: model, settings: settings) { [weak self] in self?.presentExport() }
        let hosting = NSHostingController(rootView: view)
        hosting.sceneBridgingOptions = [.toolbars, .title]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(CGSize(width: 1280, height: 860))
        window.center()
        window.setFrameAutosaveName("RecordingEditorWindow")
        window.delegate = self
        model.undoManager = window.undoManager
        model.onEditOverlay = { [weak self] overlay, frame in self?.presentOverlayEditor(overlay, frame: frame) }
    }

    private var overlaySheet: OverlayEditorSheet?

    private func presentOverlayEditor(_ overlay: VideoOverlay, frame: CGImage) {
        guard let window, overlaySheet == nil else { return }
        let sheet = OverlayEditorSheet(
            overlay: overlay, frame: frame, pointsPerPixel: model.project.manifest.pointsPerPixel, settings: settings
        ) { [weak self] edited in
            if let edited { self?.model.saveOverlay(edited) }
            self?.overlaySheet = nil
        }
        overlaySheet = sheet
        sheet.begin(on: window)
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

    /// Whether a text field of the key window is being edited (its field editor is the first responder).
    @MainActor static var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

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
                .frame(minHeight: 260)
                .overlay(alignment: .top) {
                    if let notice = model.notice {
                        Text(notice)
                            .font(.callout)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.top, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: model.notice)
                Divider()
                TransportBar(model: model)
                Divider()
                StudioTimeline(model: model)
                    .frame(height: StudioTimeline.height(for: model))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            RecordingInspector(model: model)
                .frame(width: 320)
        }
        .overlay(alignment: .bottom) {
            if let progress = model.exportProgress {
                ExportProgressBanner(progress: progress) { model.cancelExport() }
                    .padding(.bottom, StudioTimeline.height(for: model) + 70)
            } else if let message = model.exportMessage {
                Text(message)
                    .font(.callout)
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, StudioTimeline.height(for: model) + 70)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.undoManager?.undo()
                } label: {
                    Label(L("Undo"), systemImage: "arrow.uturn.backward")
                }
                .disabled(!model.canUndo)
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
            // Keys typed into a title, caption or address field belong to that field.
            guard !Self.isEditingText else { return .ignored }
            model.togglePlayback()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard !Self.isEditingText else { return .ignored }
            model.step(frames: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard !Self.isEditingText else { return .ignored }
            model.step(frames: 1)
            return .handled
        }
        .alert(
            L("Something went wrong"), isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })
        ) {
            Button(L("OK")) { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .onDeleteCommand {
            if model.selection != nil { model.cutSelection() } else { model.deleteSelectedItem() }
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
            Text(verbatim: "\(timecode(model.movieTime)) / \(timecode(model.movieDuration))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            if model.isProcessingAudio {
                ProgressView().controlSize(.mini)
                Text(L("Enhancing audio…")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button(L("Zoom"), systemImage: "plus.magnifyingglass") { model.addZoom() }
                if model.hasCamera {
                    Menu(L("Camera Layout")) {
                        ForEach(CameraArrangement.allCases, id: \.self) { arrangement in
                            Button(arrangement.title, systemImage: arrangement.symbolName) { model.addCameraSegment(arrangement) }
                        }
                    }
                }
                Menu(L("Speed")) {
                    ForEach(SpeedSegment.allowedRates, id: \.self) { rate in
                        Button(StudioTimeline.rateLabel(rate)) { model.addSpeedSegment(rate: rate) }
                    }
                }
                Button(L("Overlay…"), systemImage: "pencil.tip.crop.circle") { model.addOverlay() }
                Button(L("Caption"), systemImage: "captions.bubble") { model.addCaption() }
                Button(L("Chapter"), systemImage: "bookmark") { model.addChapter() }
            } label: {
                Label(L("Add"), systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L("Add at the playhead, or over the selected part"))
            Button {
                model.cutSelection()
            } label: {
                Label(L("Cut Selection"), systemImage: "scissors")
            }
            .disabled(model.selection == nil)
            .help(L("Remove the part selected on the timeline (Delete)"))
            Divider().frame(height: 16)
            Button {
                model.timelineScale = max(1, model.timelineScale / 1.5)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("-", modifiers: .command)
            .help(L("Zoom out of the timeline (⌘−)"))
            Slider(value: $model.timelineScale, in: 1...40)
                .frame(width: 90)
                .accessibilityLabel(L("Timeline zoom"))
            Button {
                model.timelineScale = min(40, model.timelineScale * 1.5)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("=", modifiers: .command)
            .help(L("Zoom into the timeline (⌘+)"))
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
                if !model.edit.captions.isEmpty {
                    Toggle(L("Show captions in the video"), isOn: $model.edit.captionStyle.isVisible)
                    Toggle(L("Add a subtitle track viewers can turn on"), isOn: $model.exportOptions.embedsTextTracks)
                    Toggle(L("Save subtitle files (.srt and .vtt)"), isOn: $model.exportOptions.writesSubtitleFiles)
                } else if !model.edit.chapters.isEmpty {
                    Toggle(L("Add chapters"), isOn: $model.exportOptions.embedsTextTracks)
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
