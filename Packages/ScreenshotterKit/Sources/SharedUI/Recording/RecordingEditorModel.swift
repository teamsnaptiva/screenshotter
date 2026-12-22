import AVFoundation
import AnnotationKit
import AppKit
import OSLog
import RecordingKit
import SettingsKit
import UniformTypeIdentifiers

/// Something picked on the timeline.
enum TimelineItem: Hashable {
    case zoom(UUID)
    case camera(UUID)
    case speed(UUID)
    case overlay(UUID)
    case caption(UUID)
    case chapter(UUID)
    /// The intro or outro title card, shown before and after the recording.
    case intro
    case outro
}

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
    /// Playhead on the edited movie's timeline (seconds), including title cards and speed changes.
    private(set) var movieTime: Double = 0
    private(set) var movieDuration: Double = 0
    var isPlaying = false
    /// A range picked on the timeline (recording seconds), for cutting or speeding up.
    var selection: ClosedRange<Double>?
    var selectedItem: TimelineItem?
    /// Timeline magnification: 1 fits the whole recording.
    var timelineScale: Double = 1
    var thumbnails: [CGImage] = []
    /// Audio peaks (0…1, relative to the loudest moment) across the recording, for the waveform.
    var waveform: [Float] = []
    /// Absolute audio peaks across the recording, for finding quiet stretches.
    private(set) var audioLevels: [Float] = []
    var exportProgress: Double?
    var exportMessage: String?
    /// Why the preview cannot be shown.
    var errorMessage: String?
    /// A failed action (an image that could not be imported, a style that could not be applied), shown as an alert.
    var alertMessage: String?
    /// A short confirmation shown over the preview ("Sped up 3 pauses").
    var notice: String?
    /// Options chosen in the export popover.
    var exportOptions = ExportOptions(format: .mp4(.h264), sizePreset: .fhd1080)
    /// Voice enhancement or levelling is being prepared.
    private(set) var isProcessingAudio = false
    /// Caption generation progress (0…1) while it runs.
    private(set) var captionProgress: Double?
    var captionError: String?
    var captionLocaleID: String = Transcriber.preferredLocale()?.identifier ?? Locale.current.identifier
    private(set) var styles: [StudioStyle] = StudioStyleLibrary.shared.styles
    private(set) var defaultStyleID: UUID? = StudioStyleLibrary.shared.defaultStyleID
    /// Asks the window to open the overlay editor for an overlay on a frame of the recording.
    @ObservationIgnored var onEditOverlay: ((VideoOverlay, CGImage) -> Void)?

    @ObservationIgnored private var renderer: StudioRenderer?
    /// The movie on screen, kept so changes to the look alone only swap its video composition.
    @ObservationIgnored private var playable: StudioPlayable?
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var rebuildGeneration = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var undoBase: StudioEdit?
    @ObservationIgnored private var undoTask: Task<Void, Never>?
    @ObservationIgnored private var isUndoing = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    @ObservationIgnored private var captionRun: UUID?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored var exportTask: Task<Void, Never>?
    @ObservationIgnored weak var undoManager: UndoManager? {
        didSet { observeUndoManager() }
    }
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
        restoreMissingOverlayImages()
        rebuild(keepingTime: false)
        prepareAudio()
        Task { await loadThumbnails() }
        Task { await loadWaveform() }
    }

    func tearDown() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rebuildTask?.cancel()
        undoTask?.cancel()
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        exportTask?.cancel()
        audioTask?.cancel()
        captionTask?.cancel()
        flushSave()
    }

    var duration: Double { project.manifest.duration }
    var hasCamera: Bool { project.manifest.hasCamera }
    var hasMicrophone: Bool { project.manifest.audioTracks.contains(.microphone) }
    var hasSystemAudio: Bool { project.manifest.audioTracks.contains(.system) }
    var hasKeystrokes: Bool { project.events.contains { $0.kind == .key } }
    var hasDesktopBackground: Bool { project.manifest.hasDesktopBackground }
    var isWindowRecording: Bool { project.manifest.isWindow }
    var keptRanges: [ClosedRange<Double>] { edit.keptRanges(duration: duration) }
    var title: String { project.url.deletingPathExtension().lastPathComponent }
    var timeline: EditTimeline { edit.timeline(duration: duration) }

    // MARK: - Preview

    private func editChanged(from old: StudioEdit) {
        if !isUndoing {
            // The first change of a burst registers the undo step at once, so Undo always reverts the latest change;
            // further changes within half a second (slider drags, typing) join that step.
            if undoBase == nil {
                undoBase = old
                registerUndo(restoring: old)
            }
            undoTask?.cancel()
            undoTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.undoBase = nil
            }
        }
        if old.overlays != edit.overlays { syncOverlayImages(from: old.overlays) }
        if old.audio != edit.audio { prepareAudio() }
        if let selectedItem, !exists(selectedItem) { self.selectedItem = nil }
        scheduleSave()
        scheduleRebuild()
    }

    private func registerUndo(restoring previous: StudioEdit) {
        guard let undoManager else { return }
        // An undo manager that groups explicitly needs an open group.
        guard undoManager.groupsByEvent || undoManager.groupingLevel > 0 else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                // What is undone is the edit as it is now, including changes that joined the step.
                let current = model.edit
                model.undoTask?.cancel()
                model.undoBase = nil
                model.isUndoing = true
                model.edit = previous
                model.isUndoing = false
                model.registerUndo(restoring: current)
            }
        }
        undoManager.setActionName(L("Edit Recording"))
        refreshUndoState()
    }

    /// Whether Undo and Redo are available, observable for the toolbar.
    private(set) var canUndo = false
    private(set) var canRedo = false
    @ObservationIgnored private var undoObservers: [NSObjectProtocol] = []

    func refreshUndoState() {
        canUndo = undoManager?.canUndo ?? false
        canRedo = undoManager?.canRedo ?? false
    }

    private func observeUndoManager() {
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        guard let undoManager else { return }
        let names: [Notification.Name] = [
            .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerCheckpoint,
        ]
        undoObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshUndoState() }
            }
        }
        refreshUndoState()
    }

    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.rebuild(keepingTime: true)
        }
    }

    private func rebuild(keepingTime: Bool, reassembling: Bool = false) {
        var project = self.project
        project.edit = edit
        // Builds can finish out of order; only the latest one may replace the preview.
        rebuildGeneration += 1
        let generation = rebuildGeneration
        if !reassembling, let current = playable, let item = player.currentItem {
            restyle(current, item: item, project: project, generation: generation, keepingTime: keepingTime)
            return
        }
        let source = playhead
        let movie = movieTime
        let wasInCard: Bool
        if let renderer, case .content = renderer.timeline.position(atMovieTime: movie) {
            wasInCard = false
        } else {
            wasInCard = renderer != nil
        }
        let wasPlaying = isPlaying
        Task {
            do {
                let playable = try await StudioPlayable.make(project: project, maximumSize: Self.previewSize)
                guard generation == rebuildGeneration else { return }
                let item = AVPlayerItem(asset: playable.composition)
                item.videoComposition = playable.videoComposition
                item.audioMix = playable.audioMix
                item.audioTimePitchAlgorithm = .spectral
                self.playable = playable
                renderer = playable.renderer
                movieDuration = playable.renderer.timeline.duration
                player.replaceCurrentItem(with: item)
                if keepingTime {
                    if wasInCard { seek(toMovie: min(movie, movieDuration)) } else { seek(toSource: source) }
                }
                if wasPlaying { player.play() }
                errorMessage = nil
            } catch {
                guard generation == rebuildGeneration else { return }
                logger.error("Preview failed: \(error.localizedDescription, privacy: .public)")
                errorMessage = keptRanges.isEmpty ? L("Everything is cut. Restore part of the recording to preview it.") : error.localizedDescription
                self.playable = nil
                player.replaceCurrentItem(with: nil)
            }
        }
    }

    /// Redraws the movie on screen with the current look, without reloading it: typing a title or dragging a slider
    /// keeps the playhead and playback going. Falls back to a full rebuild when the timing, audio or size changed.
    private func restyle(_ current: StudioPlayable, item: AVPlayerItem, project: StudioProject, generation: Int, keepingTime: Bool) {
        let size = Self.previewSize
        Task {
            // Wallpapers and images are drawn when the renderer is made; keep that off the main thread.
            let restyled = await Task.detached(priority: .userInitiated) { current.restyled(for: project, maximumSize: size) }.value
            guard generation == rebuildGeneration else { return }
            guard let restyled, player.currentItem === item else {
                playable = nil
                rebuild(keepingTime: keepingTime, reassembling: true)
                return
            }
            playable = restyled
            renderer = restyled.renderer
            item.videoComposition = restyled.videoComposition
            errorMessage = nil
            // A paused player keeps showing the old frame until it is asked for the current one again.
            if player.rate == 0 {
                await player.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    private func playerTimeChanged(_ time: CMTime) {
        guard let renderer, time.isValid else { return }
        movieTime = time.seconds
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
        movieTime = edited
        player.seek(to: CMTime(seconds: edited, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Moves the playhead to a time of the edited movie (used to preview title cards).
    func seek(toMovie time: Double) {
        guard let renderer else { return }
        let target = min(max(0, time), renderer.timeline.duration)
        movieTime = target
        playhead = renderer.sourceTime(forEditedTime: target)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(frames: Int) {
        player.pause()
        seek(toSource: playhead + Double(frames) / Double(max(1, project.manifest.frameRate)))
    }

    func previewIntro() {
        seek(toMovie: 0)
        player.play()
    }

    func previewOutro() {
        seek(toMovie: max(0, movieDuration - edit.outro.effectiveDuration))
        player.play()
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: - Trim and cuts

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

    // MARK: - Timeline items

    /// Shortest length of a timeline block, in seconds.
    static func minimumLength(of item: TimelineItem) -> Double {
        switch item {
        case .caption, .overlay: 0.3
        case .chapter, .intro, .outro: 0
        default: 0.5
        }
    }

    private func exists(_ item: TimelineItem) -> Bool {
        switch item {
        case .zoom(let id): edit.zoomSegments.contains { $0.id == id }
        case .camera(let id): edit.cameraSegments.contains { $0.id == id }
        case .speed(let id): edit.speedSegments.contains { $0.id == id }
        case .overlay(let id): edit.overlays.contains { $0.id == id }
        case .caption(let id): edit.captions.contains { $0.id == id }
        case .chapter(let id): edit.chapters.contains { $0.id == id }
        case .intro: edit.intro.isEnabled
        case .outro: edit.outro.isEnabled
        }
    }

    /// Moves or resizes a timeline block; times are clamped to the recording and the block's minimum length.
    func setRange(of item: TimelineItem, start: Double, end: Double) {
        let minimum = Self.minimumLength(of: item)
        let start = max(0, min(start, duration - minimum))
        let end = min(duration, max(end, start + minimum))
        switch item {
        case .zoom(let id):
            guard let index = edit.zoomSegments.firstIndex(where: { $0.id == id }) else { return }
            edit.zoomSegments[index].start = start
            edit.zoomSegments[index].end = end
        case .camera(let id):
            guard let index = edit.cameraSegments.firstIndex(where: { $0.id == id }) else { return }
            edit.cameraSegments[index].start = start
            edit.cameraSegments[index].end = end
        case .speed(let id):
            guard let index = edit.speedSegments.firstIndex(where: { $0.id == id }) else { return }
            edit.speedSegments[index].start = start
            edit.speedSegments[index].end = end
        case .overlay(let id):
            guard let index = edit.overlays.firstIndex(where: { $0.id == id }) else { return }
            edit.overlays[index].start = start
            edit.overlays[index].end = end
        case .caption(let id):
            guard let index = edit.captions.firstIndex(where: { $0.id == id }) else { return }
            edit.captions[index].start = start
            edit.captions[index].end = end
            edit.captions[index].words = []
        case .chapter(let id):
            guard let index = edit.chapters.firstIndex(where: { $0.id == id }) else { return }
            edit.chapters[index].time = start
            edit.chapters.sort { $0.time < $1.time }
        case .intro, .outro:
            // Title cards sit outside the recording; their length is set in the inspector.
            break
        }
    }

    func deleteSelectedItem() {
        guard let item = selectedItem else { return }
        switch item {
        case .zoom(let id): edit.zoomSegments.removeAll { $0.id == id }
        case .camera(let id): edit.cameraSegments.removeAll { $0.id == id }
        case .speed(let id): edit.speedSegments.removeAll { $0.id == id }
        case .overlay(let id): edit.overlays.removeAll { $0.id == id }
        case .caption(let id): edit.captions.removeAll { $0.id == id }
        case .chapter(let id): edit.chapters.removeAll { $0.id == id }
        case .intro: edit.intro.isEnabled = false
        case .outro: edit.outro.isEnabled = false
        }
        selectedItem = nil
    }

    /// Where the playhead is in the edited movie: in a title card or in the recording.
    var moviePosition: EditTimeline.Position { timeline.position(atMovieTime: movieTime) }

    /// Selects a title card and shows its first frame.
    func selectCard(intro: Bool) {
        selection = nil
        selectedItem = intro ? .intro : .outro
        player.pause()
        isPlaying = false
        // A moment into the card, past its fade-in, so its text is visible.
        let card = intro ? edit.intro : edit.outro
        let offset = min(0.6, card.effectiveDuration / 2)
        seek(toMovie: intro ? offset : max(0, movieDuration - card.effectiveDuration + offset))
    }

    /// Times a dragged edge snaps to: the playhead, trims, cuts and the edges of other blocks.
    func snapTargets(excluding item: TimelineItem?, includingTrims: Bool = true) -> [Double] {
        var targets = [0, duration, playhead]
        if includingTrims { targets += [edit.trimStart, edit.trimEnd ?? duration] }
        targets += edit.cuts.flatMap { [$0.lowerBound, $0.upperBound] }
        targets += edit.zoomSegments.filter { item != .zoom($0.id) }.flatMap { [$0.start, $0.end] }
        targets += edit.cameraSegments.filter { item != .camera($0.id) }.flatMap { [$0.start, $0.end] }
        targets += edit.speedSegments.filter { item != .speed($0.id) }.flatMap { [$0.start, $0.end] }
        targets += edit.overlays.filter { item != .overlay($0.id) }.flatMap { [$0.start, $0.end] }
        targets += edit.captions.filter { item != .caption($0.id) }.flatMap { [$0.start, $0.end] }
        targets += edit.chapters.filter { item != .chapter($0.id) }.map(\.time)
        return targets
    }

    /// `time` moved to the nearest snap target within `tolerance` seconds.
    func snapped(_ time: Double, tolerance: Double, excluding item: TimelineItem?, includingTrims: Bool = true) -> Double {
        let nearest = snapTargets(excluding: item, includingTrims: includingTrims).min { abs($0 - time) < abs($1 - time) }
        guard let nearest, abs(nearest - time) <= tolerance else { return time }
        return nearest
    }

    /// The range new blocks cover: the timeline selection, or a few seconds from the playhead up to the next block.
    private func newRange(length: Double, before others: [ClosedRange<Double>]) -> ClosedRange<Double>? {
        if let selection, selection.upperBound - selection.lowerBound >= 0.3 {
            self.selection = nil
            return selection
        }
        let start = min(playhead, max(0, duration - 0.5))
        var end = min(duration, start + length)
        if let next = others.map(\.lowerBound).filter({ $0 > start + 0.01 }).min() { end = min(end, next) }
        return end - start >= 0.3 ? start...end : nil
    }

    // MARK: - Zoom

    var selectedZoomID: UUID? {
        get {
            if case .zoom(let id) = selectedItem { return id }
            return nil
        }
        set { selectedItem = newValue.map { .zoom($0) } }
    }

    func addZoom() {
        guard let range = newRange(length: 3, before: edit.zoomSegments.map { $0.start...$0.end }) else { return }
        let segment = ZoomSegment(start: range.lowerBound, end: range.upperBound, scale: ZoomPlanner.defaultScale)
        edit.zoomSegments.append(segment)
        edit.zoomSegments.sort { $0.start < $1.start }
        selectedItem = .zoom(segment.id)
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
        guard selectedZoomID != nil else { return }
        deleteSelectedItem()
    }

    var selectedZoom: ZoomSegment? {
        selectedZoomID.flatMap { id in edit.zoomSegments.first { $0.id == id } }
    }

    /// Replaces the zooms with fresh suggestions from the recorded clicks and typing.
    func suggestZooms() {
        edit.zoomSegments = ZoomPlanner.plan(events: project.events, duration: duration)
        if case .zoom = selectedItem { selectedItem = nil }
    }

    // MARK: - Camera layouts

    /// Changes the camera layout from the playhead (or over the selection) until the next change.
    func addCameraSegment(_ arrangement: CameraArrangement) {
        guard let range = newRange(length: 5, before: edit.cameraSegments.map { $0.start...$0.end }) else { return }
        let segment = CameraSegment(start: range.lowerBound, end: range.upperBound, arrangement: arrangement)
        edit.cameraSegments.append(segment)
        edit.cameraSegments.sort { $0.start < $1.start }
        selectedItem = .camera(segment.id)
    }

    var selectedCameraSegment: CameraSegment? {
        guard case .camera(let id) = selectedItem else { return nil }
        return edit.cameraSegments.first { $0.id == id }
    }

    func setArrangement(_ arrangement: CameraArrangement, for id: UUID) {
        guard let index = edit.cameraSegments.firstIndex(where: { $0.id == id }) else { return }
        edit.cameraSegments[index].arrangement = arrangement
    }

    // MARK: - Speed

    func addSpeedSegment(rate: Double = 2) {
        guard let range = newRange(length: 3, before: edit.speedSegments.map { $0.start...$0.end }) else { return }
        let segment = SpeedSegment(start: range.lowerBound, end: range.upperBound, rate: rate)
        edit.speedSegments.append(segment)
        edit.speedSegments.sort { $0.start < $1.start }
        selectedItem = .speed(segment.id)
    }

    var selectedSpeedSegment: SpeedSegment? {
        guard case .speed(let id) = selectedItem else { return nil }
        return edit.speedSegments.first { $0.id == id }
    }

    func setRate(_ rate: Double, for id: UUID) {
        guard let index = edit.speedSegments.firstIndex(where: { $0.id == id }) else { return }
        edit.speedSegments[index].rate = rate
    }

    /// Plays quiet, motionless stretches at 4× (skipping parts that already have a speed).
    func speedUpPauses() {
        let pauses = PauseDetector.pauses(events: project.events, levels: audioLevels, duration: duration)
        let kept = keptRanges
        let existing = edit.speedSegments.map { $0.start...$0.end }
        let additions = pauses.filter { pause in
            !existing.contains { $0.overlaps(pause) } && kept.contains { $0.overlaps(pause) }
        }
        .map { SpeedSegment(start: $0.lowerBound, end: $0.upperBound, rate: 4) }
        guard !additions.isEmpty else {
            showNotice(L("No long pauses found"))
            return
        }
        edit.speedSegments = (edit.speedSegments + additions).sorted { $0.start < $1.start }
        let saved = additions.reduce(0) { $0 + ($1.end - $1.start) * 0.75 }
        showNotice(LF("Sped up %lld pauses, %@ shorter", additions.count, Self.shortDuration(saved)))
    }

    static func shortDuration(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 60 ? [.minute, .second] : [.second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: max(1, seconds.rounded())) ?? "\(Int(seconds))s"
    }

    // MARK: - Captions

    var availableCaptionLocales: [Locale] { Transcriber.availableLocales() }

    var selectedCaption: Caption? {
        guard case .caption(let id) = selectedItem else { return nil }
        return edit.captions.first { $0.id == id }
    }

    /// Transcribes the microphone on this Mac and replaces the captions.
    func generateCaptions() {
        captionTask?.cancel()
        captionError = nil
        captionProgress = 0
        flushSave()
        let project = self.project
        let locale = Locale(identifier: captionLocaleID)
        // Only the latest run may report progress, errors or results.
        let run = UUID()
        captionRun = run
        captionTask = Task { [weak self] in
            do {
                // Cleaned-up audio is recognized more reliably.
                try await AudioEnhancer.prepare(project)
                let words = try await Transcriber.transcribe(project, locale: locale) { value in
                    Task { @MainActor in
                        guard let self, self.captionRun == run, self.captionProgress != nil else { return }
                        self.captionProgress = value
                    }
                }
                try Task.checkCancellation()
                guard let self, self.captionRun == run else { return }
                self.captionProgress = nil
                let captions = CaptionBuilder.captions(from: words)
                if captions.isEmpty {
                    self.captionError = L("No speech was found in the microphone recording.")
                } else {
                    var updated = self.edit
                    updated.captions = captions
                    updated.captionStyle.isVisible = true
                    updated.captionLanguage = locale.identifier(.bcp47)
                    self.edit = updated
                }
            } catch {
                guard let self, self.captionRun == run else { return }
                self.captionProgress = nil
                // Cancelling stops recognition with its own error; that is not a failure to report.
                if !(error is CancellationError), !Task.isCancelled { self.captionError = error.localizedDescription }
            }
        }
    }

    func cancelCaptions() {
        captionRun = nil
        captionTask?.cancel()
        captionProgress = nil
    }

    func updateCaptionText(_ id: UUID, _ text: String) {
        guard let index = edit.captions.firstIndex(where: { $0.id == id }), edit.captions[index].text != text else { return }
        edit.captions[index].text = text
        // Word timings no longer match hand-edited text.
        edit.captions[index].words = []
    }

    func addCaption() {
        guard let range = newRange(length: 2.5, before: edit.captions.map { $0.start...$0.end }) else { return }
        let caption = Caption(start: range.lowerBound, end: range.upperBound, text: L("New caption"))
        edit.captions.append(caption)
        edit.captions.sort { $0.start < $1.start }
        selectedItem = .caption(caption.id)
    }

    /// Captions as subtitle text on the edited movie's timeline.
    func subtitles(webVTT: Bool) -> String {
        let cues = CaptionBuilder.movieCaptions(edit.captions, timeline: timeline)
        return webVTT ? CaptionBuilder.webVTT(cues) : CaptionBuilder.srt(cues)
    }

    // MARK: - Overlays

    var selectedOverlay: VideoOverlay? {
        guard case .overlay(let id) = selectedItem else { return nil }
        return edit.overlays.first { $0.id == id }
    }

    /// Opens the annotation editor on the frame under the playhead for a new overlay.
    func addOverlay() {
        player.pause()
        let range = newRange(length: 3, before: []) ?? max(0, duration - 3)...duration
        let overlay = VideoOverlay(start: range.lowerBound, end: range.upperBound, annotations: [])
        openOverlayEditor(for: overlay, at: range.lowerBound)
    }

    func editOverlay(_ id: UUID) {
        guard let overlay = edit.overlays.first(where: { $0.id == id }) else { return }
        player.pause()
        let time = (overlay.start...overlay.end).contains(playhead) ? playhead : overlay.start
        openOverlayEditor(for: overlay, at: time)
    }

    private func openOverlayEditor(for overlay: VideoOverlay, at time: Double) {
        let url = project.screenMovieURL
        Task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            do {
                let frame = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
                onEditOverlay?(overlay, frame)
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    /// Stores an overlay edited in the annotation editor; an overlay without annotations is removed.
    func saveOverlay(_ overlay: VideoOverlay) {
        var overlay = overlay
        overlay.annotations = overlay.annotations.filter(OverlayRendering.isSupported)
        if overlay.annotations.isEmpty {
            edit.overlays.removeAll { $0.id == overlay.id }
            return
        }
        if let index = edit.overlays.firstIndex(where: { $0.id == overlay.id }) {
            edit.overlays[index] = overlay
        } else {
            edit.overlays.append(overlay)
            edit.overlays.sort { $0.start < $1.start }
        }
        selectedItem = .overlay(overlay.id)
    }

    /// Keeps each overlay's rendered picture in step with its annotations (including after undo).
    private func syncOverlayImages(from old: [VideoOverlay]) {
        let previous = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for overlay in edit.overlays where previous[overlay.id]?.annotations != overlay.annotations {
            renderOverlayImage(overlay)
        }
        let current = Set(edit.overlays.map(\.id))
        for id in previous.keys where !current.contains(id) {
            OverlayRendering.remove(id, in: project)
        }
    }

    private func restoreMissingOverlayImages() {
        for overlay in edit.overlays where !FileManager.default.fileExists(atPath: project.overlayImageURL(overlay.id).path) {
            renderOverlayImage(overlay)
        }
    }

    private func renderOverlayImage(_ overlay: VideoOverlay) {
        do {
            try OverlayRendering.save(overlay, in: project)
        } catch {
            logger.error("Could not draw an overlay: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Chapters and cards

    func addChapter() {
        let time = playhead
        guard !edit.chapters.contains(where: { abs($0.time - time) < 0.5 }) else { return }
        let chapter = Chapter(time: time, title: LF("Chapter %lld", edit.chapters.count + 1))
        edit.chapters.append(chapter)
        edit.chapters.sort { $0.time < $1.time }
        selectedItem = .chapter(chapter.id)
    }

    func renameChapter(_ id: UUID, to title: String) {
        guard let index = edit.chapters.firstIndex(where: { $0.id == id }) else { return }
        edit.chapters[index].title = title
    }

    /// Copies "0:00 Title" lines for a video description.
    func copyChapterList() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CaptionBuilder.chapterList(edit.chapters, timeline: timeline), forType: .string)
        showNotice(L("Chapters copied"))
    }

    // MARK: - Images

    /// Copies an image into the project and returns its file name there.
    func importImage(from url: URL, prefix: String) -> String? {
        let name = "\(prefix)-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased())"
        let destination = project.assetURL(name)
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destination)
            return name
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    func chooseImage(prefix: String, completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let self, let name = self.importImage(from: url, prefix: prefix) else { return }
                completion(name)
            }
        }
    }

    // MARK: - Audio

    /// Builds the enhanced or levelled audio for the current settings, then refreshes the preview.
    private func prepareAudio() {
        var project = self.project
        project.edit = edit
        guard AudioEnhancer.needsPreparation(project) else { return }
        audioTask?.cancel()
        isProcessingAudio = true
        let snapshot = project
        // Not detached: cancelling this task (new settings, editor closed) stops the processing too.
        audioTask = Task(priority: .userInitiated) { [weak self] in
            do {
                try await AudioEnhancer.prepare(snapshot)
                guard !Task.isCancelled, let self else { return }
                self.isProcessingAudio = false
                // The processed audio is a new track: the movie is assembled again.
                self.rebuild(keepingTime: true, reassembling: true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isProcessingAudio = false
                self.logger.error("Audio processing failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Styles

    func saveStyle(named name: String) {
        flushSave()
        do {
            try StudioStyleLibrary.shared.save(name: name, from: project)
            styles = StudioStyleLibrary.shared.styles
            showNotice(LF("Saved style “%@”", name))
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func applyStyle(_ style: StudioStyle) {
        var project = self.project
        project.edit = edit
        do {
            try StudioStyleLibrary.shared.apply(style, to: &project)
            edit = project.edit
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func setDefaultStyle(_ id: UUID?) {
        try? StudioStyleLibrary.shared.setDefault(id)
        defaultStyleID = StudioStyleLibrary.shared.defaultStyleID
    }

    func deleteStyle(_ id: UUID) {
        try? StudioStyleLibrary.shared.delete(id)
        styles = StudioStyleLibrary.shared.styles
        defaultStyleID = StudioStyleLibrary.shared.defaultStyleID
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
            project.manifest.version = max(project.manifest.version, StudioManifest.currentVersion)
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
        // Enough frames to fill the timeline when it is magnified.
        let count = min(120, max(14, Int(duration / 2)))
        var images: [CGImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { images.append(image) }
        }
        thumbnails = images
    }

    private func loadWaveform() async {
        let url = project.screenMovieURL
        let buckets = min(4000, max(600, Int(duration * 10)))
        let levels = await Task.detached(priority: .utility) { await Self.peaks(of: url, buckets: buckets) }.value
        audioLevels = levels
        let maximum = max(0.001, levels.max() ?? 1)
        waveform = levels.map { min(1, $0 / maximum) }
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
        return peaks
    }
}
