import AVFoundation
import AVKit
import AppKit
import ExportKit
import RecordingKit
import SwiftUI

/// A small window to play, trim and export an instant recording (MP4 or GIF).
@MainActor
public final class MovieTrimWindowController: NSWindowController, NSWindowDelegate {
    public let movieURL: URL
    public var onClose: ((MovieTrimWindowController) -> Void)?
    private let model: MovieTrimModel

    public init(movieURL: URL) {
        self.movieURL = movieURL
        model = MovieTrimModel(url: movieURL)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = movieURL.deletingPathExtension().lastPathComponent
        window.representedURL = movieURL
        window.minSize = CGSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        super.init(window: window)
        let hosting = NSHostingController(rootView: MovieTrimView(model: model))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(CGSize(width: 900, height: 620))
        window.center()
        window.setFrameAutosaveName("MovieTrimWindow")
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        model.player.pause()
        model.exportTask?.cancel()
        onClose?(self)
    }
}

@MainActor
@Observable
final class MovieTrimModel {
    let url: URL
    let player: AVPlayer
    var duration: Double = 0
    var trimStart: Double = 0
    var trimEnd: Double = 0
    var pixelSize: CGSize = .zero
    var exportProgress: Double?
    var exportMessage: String?
    var gifFrameRate = 15
    var gifWidth = 960
    var gifDithering = false
    @ObservationIgnored var exportTask: Task<Void, Never>?
    @ObservationIgnored weak var playerView: AVPlayerView?

    init(url: URL) {
        self.url = url
        player = AVPlayer(url: url)
        Task { await load() }
    }

    private func load() async {
        let asset = AVURLAsset(url: url)
        duration = (try? await asset.load(.duration).seconds) ?? 0
        trimEnd = duration
        if let track = try? await asset.loadTracks(withMediaType: .video).first, let size = try? await track.load(.naturalSize) {
            pixelSize = size
            gifWidth = min(gifWidth, Int(size.width))
        }
    }

    var isTrimmed: Bool { trimStart > 0.01 || trimEnd < duration - 0.01 }
    var trimmedDuration: Double { max(0, trimEnd - trimStart) }

    /// Opens AVKit's trimming bar and keeps the chosen range.
    func beginTrimming() {
        guard let playerView, playerView.canBeginTrimming else { return }
        playerView.beginTrimming { [weak self] result in
            guard result == .okButton else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyTrimFromPlayer() }
            }
        }
    }

    private func applyTrimFromPlayer() {
        guard let item = player.currentItem else { return }
        let start = item.reversePlaybackEndTime
        let end = item.forwardPlaybackEndTime
        trimStart = start.isValid ? max(0, start.seconds) : 0
        trimEnd = end.isValid ? min(duration, end.seconds) : duration
    }

    func resetTrim() {
        trimStart = 0
        trimEnd = duration
        player.currentItem?.reversePlaybackEndTime = .invalid
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    var estimatedGIFSize: Int64 {
        guard pixelSize.width > 0 else { return 0 }
        let options = ExportOptions(format: .gif, gifFrameRate: gifFrameRate, gifMaximumWidth: gifWidth)
        return ExportOptions.estimatedGIFBytes(pixelSize: options.gifSize(for: pixelSize), seconds: trimmedDuration, frameRate: gifFrameRate)
    }

    func saveTrimmedCopy() {
        let base = url.deletingPathExtension().lastPathComponent + " " + L("(trimmed)")
        let destination = FilenameTemplate.uniqueURL(in: url.deletingLastPathComponent(), baseName: base, fileExtension: "mp4")
        let range = CMTimeRange(start: CMTime(seconds: trimStart, preferredTimescale: 600), end: CMTime(seconds: trimEnd, preferredTimescale: 600))
        let source = url
        run(destination: destination) { progress in
            // Cutting on the exact frame re-encodes the video; the audio mix is copied as is.
            try await MovieFinalizer.finalize(source: source, destination: destination, timeRange: range, exactTrim: true, progress: progress)
        }
    }

    func exportGIF() {
        let base = url.deletingPathExtension().lastPathComponent
        let destination = FilenameTemplate.uniqueURL(in: url.deletingLastPathComponent(), baseName: base, fileExtension: "gif")
        let options = ExportOptions(
            format: .gif, gifFrameRate: gifFrameRate, gifMaximumWidth: gifWidth, gifDithering: gifDithering,
            timeRange: isTrimmed ? trimStart...trimEnd : nil)
        let source = url
        run(destination: destination) { progress in
            try await MovieExporter.export(movie: source, options: options, to: destination, progress: progress)
        }
    }

    private func run(destination: URL, _ work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> Void) {
        exportTask?.cancel()
        exportProgress = 0
        exportMessage = nil
        exportTask = Task { [weak self] in
            do {
                try await work { value in Task { @MainActor in self?.exportProgress = value } }
                self?.exportProgress = nil
                self?.exportMessage = LF("Saved %@", destination.lastPathComponent)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch is CancellationError {
                self?.exportProgress = nil
            } catch {
                self?.exportProgress = nil
                self?.exportMessage = error.localizedDescription
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
        exportProgress = nil
    }
}

private struct PlayerViewRepresentable: NSViewRepresentable {
    var model: MovieTrimModel

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = model.player
        view.controlsStyle = .floating
        view.showsSharingServiceButton = true
        view.allowsPictureInPicturePlayback = true
        model.playerView = view
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}

private struct MovieTrimView: View {
    @Bindable var model: MovieTrimModel

    var body: some View {
        VStack(spacing: 0) {
            PlayerViewRepresentable(model: model)
                .background(Color.black)
            Divider()
            HStack(spacing: 12) {
                Button {
                    model.beginTrimming()
                } label: {
                    Label(L("Trim…"), systemImage: "timeline.selection")
                }
                .help(L("Choose the part to keep"))
                if model.isTrimmed {
                    Text(LF("%@ – %@ (%@)", Self.format(model.trimStart), Self.format(model.trimEnd), Self.format(model.trimmedDuration)))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(L("Reset")) { model.resetTrim() }
                        .buttonStyle(.link)
                }
                Spacer()
                if let progress = model.exportProgress {
                    ProgressView(value: progress)
                        .frame(width: 140)
                    Button(L("Cancel")) { model.cancelExport() }
                } else {
                    if let message = model.exportMessage {
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    gifMenu
                    Button {
                        model.saveTrimmedCopy()
                    } label: {
                        Label(L("Save Trimmed Copy"), systemImage: "square.and.arrow.down")
                    }
                    .disabled(!model.isTrimmed)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(12)
        }
        .frame(minWidth: 560, minHeight: 420)
    }

    private var gifMenu: some View {
        Menu {
            Picker(L("Frame rate"), selection: $model.gifFrameRate) {
                ForEach([10, 15, 20, 24], id: \.self) { Text(LF("%lld fps", $0)).tag($0) }
            }
            Picker(L("Width"), selection: $model.gifWidth) {
                ForEach([480, 640, 800, 960, 1280], id: \.self) { Text(LF("%lld px", $0)).tag($0) }
            }
            Toggle(L("Smooth gradients (dithering)"), isOn: $model.gifDithering)
            Divider()
            Text(LF("About %@", ByteCountFormatter.string(fromByteCount: model.estimatedGIFSize, countStyle: .file)))
        } label: {
            Label(L("Export GIF"), systemImage: "photo.stack")
        } primaryAction: {
            model.exportGIF()
        }
        .fixedSize()
        .help(L("Export as an animated GIF (click the arrow for options)"))
    }

    static func format(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        let rest = total - Double(minutes * 60)
        return String(format: "%d:%04.1f", minutes, rest)
    }
}
