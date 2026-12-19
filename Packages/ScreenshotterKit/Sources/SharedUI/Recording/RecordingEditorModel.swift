import AVFoundation
import AppKit
import OSLog
import RecordingKit
import SettingsKit

/// State of the recording editor: the project, its edit, playback and export.
@MainActor
@Observable
final class RecordingEditorModel {
    private(set) var project: StudioProject
    /// The user's edit; every change refreshes the preview, is saved into the project and can be undone.
    var edit: StudioEdit {
        didSet {
            guard edit != oldValue else { return }
            editChanged(from: oldValue)
        }
    }

    let player = AVPlayer()
    /// Playhead on the recording's own timeline (seconds), including cut parts.
    var playhead: Double = 0
    var isPlaying = false
    /// A range picked on the timeline (recording seconds), for cutting.
    var selection: ClosedRange<Double>?
    var selectedZoomID: UUID?
    var thumbnails: [CGImage] = []
    /// Audio peaks (0…1) across the recording, for the waveform.
    var waveform: [Float] = []
    var exportProgress: Double?
    var exportMessage: String?
    var errorMessage: String?
    /// Options chosen in the export popover.
    var exportOptions = ExportOptions(format: .mp4(.h264), sizePreset: .fhd1080)

    @ObservationIgnored private var renderer: StudioRenderer?
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var undoBase: StudioEdit?
    @ObservationIgnored private var undoTask: Task<Void, Never>?
    @ObservationIgnored private var isUndoing = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored var exportTask: Task<Void, Never>?
    @ObservationIgnored weak var undoManager: UndoManager?
    private let logger = Logger(subsystem: "dev.screenshotter.Screenshotter", category: "RecordingEditor")

    /// The preview renders at most this size; exports use full resolution.
    static let previewSize = CGSize(width: 1600, height: 1000)

    init(project: StudioProject) {
        self.project = project
        edit = project.edit
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerTimeChanged(time) }
        }
        rebuild(keepingTime: false)
        Task { await loadThumbnails() }
        Task { await loadWaveform() }
    }

    func tearDown() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rebuildTask?.cancel()
        exportTask?.cancel()
        flushSave()
    }

    var duration: Double { project.manifest.duration }
    var editedDuration: Double { edit.editedDuration(duration: duration) }
    var hasCamera: Bool { project.manifest.hasCamera }
    var hasMicrophone: Bool { project.manifest.audioTracks.contains(.microphone) }
    var hasSystemAudio: Bool { project.manifest.audioTracks.contains(.system) }
    var hasKeystrokes: Bool { project.events.contains { $0.kind == .key } }
    var keptRanges: [ClosedRange<Double>] { edit.keptRanges(duration: duration) }
    var title: String { project.url.deletingPathExtension().lastPathComponent }

    // MARK: - Preview

    private func editChanged(from old: StudioEdit) {
        if !isUndoing {
            if undoBase == nil { undoBase = old }
            undoTask?.cancel()
            undoTask = Task { [weak self] in
                // Slider drags settle into one undo step.
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.commitUndoStep()
            }
        }
        scheduleSave()
        scheduleRebuild()
    }

    private func commitUndoStep() {
        guard let base = undoBase, base != edit else {
            undoBase = nil
            return
        }
        undoBase = nil
        registerUndo(restoring: base)
    }

    private func registerUndo(restoring previous: StudioEdit) {
        let current = edit
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.isUndoing = true
                model.edit = previous
                model.isUndoing = false
                model.registerUndo(restoring: current)
            }
        }
        undoManager?.setActionName(L("Edit Recording"))
    }

    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.rebuild(keepingTime: true)
        }
    }

    private func rebuild(keepingTime: Bool) {
        var project = self.project
        project.edit = edit
        let source = playhead
        let wasPlaying = isPlaying
        Task {
            do {
                let playable = try await StudioPlayable.make(project: project, maximumSize: Self.previewSize)
                let item = AVPlayerItem(asset: playable.composition)
                item.videoComposition = playable.videoComposition
                item.audioMix = playable.audioMix
                renderer = playable.renderer
                player.replaceCurrentItem(with: item)
                if keepingTime { seek(toSource: source) }
                if wasPlaying { player.play() }
                errorMessage = nil
            } catch {
                logger.error("Preview failed: \(error.localizedDescription, privacy: .public)")
                errorMessage = keptRanges.isEmpty ? L("Everything is cut. Restore part of the recording to preview it.") : error.localizedDescription
                player.replaceCurrentItem(with: nil)
            }
        }
    }

    private func playerTimeChanged(_ time: CMTime) {
        guard let renderer, time.isValid else { return }
        playhead = renderer.sourceTime(forEditedTime: time.seconds)
        isPlaying = player.rate != 0
    }

    func togglePlayback() {
        if player.rate != 0 {
            player.pause()
        } else {
            if let item = player.currentItem, item.currentTime() >= item.duration - CMTime(value: 1, timescale: 30) {
                player.seek(to: .zero)
            }
            player.play()
        }
        isPlaying = player.rate != 0
    }

    /// Moves the playhead to a recording time; cut parts snap to the next kept moment.
    func seek(toSource time: Double) {
        let ranges = keptRanges
        var target = min(max(0, time), duration)
        if !ranges.contains(where: { $0.contains(target) }) {
            target = ranges.first { $0.lowerBound >= target }?.lowerBound ?? ranges.last?.upperBound ?? 0
        }
        playhead = target
        guard let renderer, let edited = renderer.editedTime(forSourceTime: target) else { return }
        player.seek(to: CMTime(seconds: edited, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(frames: Int) {
        player.pause()
        seek(toSource: playhead + Double(frames) / Double(max(1, project.manifest.frameRate)))
    }

    // MARK: - Timeline edits

    func setTrim(start: Double? = nil, end: Double? = nil) {
        var updated = edit
        if let start { updated.trimStart = min(max(0, start), (updated.trimEnd ?? duration) - 0.2) }
        if let end { updated.trimEnd = max(min(duration, end), updated.trimStart + 0.2) }
        edit = updated
    }

    /// Removes the selected range from the movie.
    func cutSelection() {
        guard let selection, selection.upperBound - selection.lowerBound > 0.05 else { return }
        var updated = edit
        updated.cuts.append(selection)
        updated.cuts = Self.merged(updated.cuts)
        edit = updated
        self.selection = nil
    }

    func restoreCut(_ cut: ClosedRange<Double>) {
        edit.cuts.removeAll { $0 == cut }
    }

    static func merged(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    func addZoom() {
        let start = max(0, playhead - 0.3)
        let end = min(duration, start + 3)
        guard end - start > 0.5 else { return }
        let segment = ZoomSegment(start: start, end: end, scale: ZoomPlanner.defaultScale)
        edit.zoomSegments.append(segment)
        edit.zoomSegments.sort { $0.start < $1.start }
        selectedZoomID = segment.id
    }

    func updateZoom(_ id: UUID, _ change: (inout ZoomSegment) -> Void) {
        guard let index = edit.zoomSegments.firstIndex(where: { $0.id == id }) else { return }
        var segment = edit.zoomSegments[index]
        change(&segment)
        segment.start = max(0, min(segment.start, duration - 0.5))
        segment.end = min(duration, max(segment.end, segment.start + 0.5))
        segment.scale = min(4, max(1.1, segment.scale))
        edit.zoomSegments[index] = segment
    }

    func deleteSelectedZoom() {
        guard let id = selectedZoomID else { return }
        edit.zoomSegments.removeAll { $0.id == id }
        selectedZoomID = nil
    }

    var selectedZoom: ZoomSegment? {
        selectedZoomID.flatMap { id in edit.zoomSegments.first { $0.id == id } }
    }

    /// Replaces the zooms with fresh suggestions from the recorded clicks and typing.
    func suggestZooms() {
        edit.zoomSegments = ZoomPlanner.plan(events: project.events, duration: duration)
        selectedZoomID = nil
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        var project = self.project
        project.edit = edit
        do {
            try project.saveEdit()
            self.project = project
        } catch {
            logger.error("Could not save the edit: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Export

    func export(options: ExportOptions, to destination: URL, completion: @escaping (URL) -> Void) {
        flushSave()
        exportTask?.cancel()
        exportProgress = 0
        exportMessage = nil
        var project = self.project
        project.edit = edit
        exportTask = Task { [weak self] in
            do {
                try await MovieExporter.export(project: project, options: options, to: destination) { value in
                    Task { @MainActor in self?.exportProgress = value }
                }
                self?.exportProgress = nil
                completion(destination)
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

    /// Output size of an export with `preset`.
    func exportSize(for preset: VideoSizePreset) -> CGSize {
        StudioLayout(manifest: project.manifest, edit: edit, preset: preset).canvasSize
    }

    // MARK: - Timeline media

    private func loadThumbnails() async {
        let asset = AVURLAsset(url: project.screenMovieURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 240, height: 240)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let count = 14
        var images: [CGImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { images.append(image) }
        }
        thumbnails = images
    }

    private func loadWaveform() async {
        let url = project.screenMovieURL
        waveform = await Task.detached(priority: .utility) { await Self.peaks(of: url, buckets: 600) }.value
    }

    /// Peak level per bucket of all audio tracks mixed together.
    nonisolated static func peaks(of url: URL, buckets: Int) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
            let duration = try? await asset.load(.duration).seconds, duration > 0, let reader = try? AVAssetReader(asset: asset)
        else { return [] }
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: tracks,
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            ])
        reader.add(output)
        guard reader.startReading() else { return [] }
        var peaks = [Float](repeating: 0, count: buckets)
        let samplesPerBucket = max(1, Int(duration * 8_000) / buckets)
        var sampleIndex = 0
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
                let pointer
            else { continue }
            let count = length / MemoryLayout<Float>.size
            pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
                for index in 0..<count {
                    let bucket = min(buckets - 1, sampleIndex / samplesPerBucket)
                    peaks[bucket] = max(peaks[bucket], abs(samples[index]))
                    sampleIndex += 1
                }
            }
        }
        let maximum = max(0.001, peaks.max() ?? 1)
        return peaks.map { min(1, $0 / maximum) }
    }
}
