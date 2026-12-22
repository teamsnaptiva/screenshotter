import AVFoundation
import AppKit
import CaptureKit
import CoreMedia
import ImageIO
import OSLog
import UniformTypeIdentifiers

/// Something the user should know while recording.
public enum RecordingWarning: Equatable, Sendable {
    /// The Mac is hot; the frame rate was lowered to keep recording smoothly.
    case reducedFrameRate(Int)
    /// The frame rate is back to normal.
    case restoredFrameRate(Int)
    /// Free disk space is running out; the recording was stopped to keep what was captured.
    case lowDiskSpace
    /// The encoder could not keep up for a moment.
    case droppedFrames(Int)
}

/// Why a recording stopped without the user pressing Stop.
public enum RecordingAutoStopReason: Equatable, Sendable {
    case maximumDuration
    case lowDiskSpace
    /// The system stopped the capture (for example from the menu bar's screen sharing indicator) or the window closed.
    case captureEnded
}

/// One screen recording from start to finished file.
@MainActor
public final class RecordingSession {
    public enum State: Equatable, Sendable {
        case idle
        case starting
        case recording
        case paused
        case finishing
        case finished
        case failed
        case cancelled
    }

    public let request: RecordingRequest
    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    public var onStateChange: ((State) -> Void)?
    public var onWarning: ((RecordingWarning) -> Void)?
    public var onAutoStop: ((RecordingAutoStopReason) -> Void)?
    /// Microphone input level (0…1), a few times per second.
    public var onMicrophoneLevel: ((Float) -> Void)?
    /// Where the presenter put the camera bubble; a studio recording places the camera in this corner. The bubble can
    /// be moved while recording, so the corner it ends up in wins.
    public var cameraCorner: CameraCorner

    /// Pixel size of the recorded video.
    public private(set) var outputSize: CGSize = .zero
    public private(set) var effectiveCodec: VideoCodec
    public private(set) var effectiveFrameRate: Int
    /// The resolved capture target, available once started.
    public private(set) var streamTarget: StreamTarget?

    private let captureService: ScreenCaptureService
    private let workingDirectory: URL
    private let includedWindowNumbers: () -> [Int]
    private let camera: CameraSource?
    private let queue = DispatchQueue(label: "dev.screenshotter.recording", qos: .userInteractive)
    private let timeline = SharedTimeline()
    private var writer: MovieWriter?
    private var cameraWriter: MovieWriter?
    private var screen: ScreenSource?
    private var microphone: MicrophoneSource?
    private var events: EventRecorder?
    private var windowFrame: CGRect = .zero
    private var windowFrameTimer: Timer?
    private var healthTimer: Timer?
    private var reducedFrameRate = false
    private var reportedDrops = 0
    private var autoStopped = false
    private var sourceApplication: String?
    private let createdAt = Date()
    private let logger = Logger(subsystem: "dev.screenshotter.RecordingKit", category: "Session")

    /// Minimum free space before a recording stops on its own.
    static let minimumFreeBytes: Int64 = 512 * 1024 * 1024

    /// - Parameters:
    ///   - workingDirectory: folder for the raw and finished files (a studio package in studio mode); created if needed.
    ///   - includedWindowNumbers: the app's own windows that belong in an instant recording (camera bubble, effects).
    ///   - camera: the running camera whose frames a studio recording writes to its own track.
    public init(
        request: RecordingRequest, captureService: ScreenCaptureService, workingDirectory: URL, includedWindowNumbers: @escaping () -> [Int] = { [] },
        camera: CameraSource? = nil
    ) {
        self.request = request
        self.captureService = captureService
        self.workingDirectory = workingDirectory
        self.includedWindowNumbers = includedWindowNumbers
        self.camera = request.mode == .studio ? camera : nil
        cameraCorner = request.cameraCorner ?? .bottomRight
        let codec = EncoderSupport.effectiveCodec(for: request.codec)
        effectiveCodec = codec
        effectiveFrameRate = EncoderSupport.effectiveFrameRate(request.frameRate, codec: codec)
    }

    /// Recorded time so far, excluding pauses.
    public var elapsed: TimeInterval {
        timeline.recordedDuration(at: HostClock.now).seconds
    }

    private var isStudio: Bool { request.mode == .studio }

    /// Studio window recordings keep the window's rounded corners transparent.
    private var keepsAlpha: Bool {
        guard isStudio, case .window = request.target else { return false }
        return true
    }

    public var isMicrophoneMuted = false {
        didSet {
            let muted = isMicrophoneMuted
            let microphone = self.microphone
            queue.async { microphone?.isMuted = muted }
        }
    }

    public var hasMicrophone: Bool { microphone != nil }

    public var statistics: RecordingStatistics { writer?.statistics ?? RecordingStatistics() }

    // MARK: - Lifecycle

    /// Resolves the target, opens the devices and starts capturing.
    public func start() async throws {
        guard state == .idle else { return }
        state = .starting
        sourceApplication = NSWorkspace.shared.frontmostApplication?.localizedName
        do {
            try await startCapture()
            state = .recording
            startHealthMonitor()
            logger.notice(
                "Recording \(Int(self.outputSize.width))×\(Int(self.outputSize.height)) at \(self.effectiveFrameRate) fps, \(self.effectiveCodec.rawValue, privacy: .public)"
            )
        } catch {
            await tearDown(deleteFiles: true)
            state = .failed
            throw error
        }
    }

    private func startCapture() async throws {
        if request.recordsMicrophone, !(await CaptureDevices.requestAccess(for: .audio)) {
            throw RecordingError.permissionDenied("microphone")
        }
        let target = try await resolveTarget()
        streamTarget = target
        outputSize = request.sizePreset.fit(target.pixelSize)
        if isStudio {
            // Studio keeps full detail for zooming; exports choose their own size. 4K is plenty and keeps files sane.
            outputSize = VideoSizePreset.uhd2160.fit(target.pixelSize)
        }
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        try ensureFreeSpace()

        var audio: [AudioTrackKind: AudioSourceFormat] = [:]
        if request.recordsSystemAudio { audio[.system] = ScreenSource.systemAudioFormat }
        if request.recordsMicrophone { audio[.microphone] = MicrophoneSource.format }
        let quality: RecordingQuality = isStudio ? .maximum : request.quality
        let encoding = VideoEncoding(
            pixelSize: outputSize, codec: effectiveCodec, frameRate: effectiveFrameRate,
            bitrate: videoBitrate(pixelSize: outputSize, frameRate: effectiveFrameRate, codec: effectiveCodec, quality: quality), keepsAlpha: keepsAlpha)
        let writer = try MovieWriter(url: rawMovieURL, encoding: encoding, audio: audio, queue: queue, timeline: timeline)
        self.writer = writer

        if let camera {
            let size = camera.frameSize
            let cameraEncoding = VideoEncoding(
                pixelSize: size, codec: effectiveCodec, frameRate: 30,
                bitrate: videoBitrate(pixelSize: size, frameRate: 30, codec: effectiveCodec, quality: .high))
            let cameraWriter = try MovieWriter(
                url: workingDirectory.appendingPathComponent("camera.mov"), encoding: cameraEncoding, audio: [:], queue: queue, timeline: timeline,
                drivesTimeline: false)
            self.cameraWriter = cameraWriter
            camera.startDelivering(on: queue) { sample in cameraWriter.appendVideo(sample) }
        }

        let screen = ScreenSource(
            target: target, outputSize: outputSize, frameRate: effectiveFrameRate, showsCursor: request.showsCursor && !isStudio,
            capturesAudio: request.recordsSystemAudio, queue: queue, keepsAlpha: keepsAlpha)
        screen.onVideo = { [writer] sample in writer.appendVideo(sample) }
        screen.onAudio = { [writer] sample in writer.appendAudio(sample, track: .system) }
        screen.onStop = { [weak self] _ in self?.autoStop(.captureEnded) }
        self.screen = screen

        if request.recordsMicrophone {
            let microphone = try MicrophoneSource(deviceID: request.microphoneID, queue: queue)
            microphone.onAudio = { [writer] sample in writer.appendAudio(sample, track: .microphone) }
            microphone.onLevel = { [weak self] level in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onMicrophoneLevel?(level) } }
            }
            microphone.isMuted = isMicrophoneMuted
            self.microphone = microphone
            microphone.start()
        }
        if isStudio {
            try startEventRecorder(target: target)
            saveDesktopPicture(for: target)
        }
        try RecordingSessionInfo(
            request: request, audioTrackKinds: writer.audioTrackKinds, pixelWidth: Int(outputSize.width), pixelHeight: Int(outputSize.height),
            pointsPerPixel: Double(target.pointSize.width / max(1, outputSize.width)), frameRate: effectiveFrameRate, codec: effectiveCodec,
            isWindow: target.windowID != nil, createdAt: createdAt, sourceApplication: sourceApplication
        ).write(to: workingDirectory)
        try await screen.start()
    }

    /// Keeps a copy of the desktop picture for the editor's blurred-desktop background.
    private func saveDesktopPicture(for target: StreamTarget) {
        let screen = NSScreen.screens.first { $0.frame.intersects(target.screenFrame) } ?? NSScreen.main
        guard let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2560] as CFDictionary),
            let destination = CGImageDestinationCreateWithURL(
                workingDirectory.appendingPathComponent("desktop.jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    private func startEventRecorder(target: StreamTarget) throws {
        let contentFrame: () -> CGRect
        if let windowID = target.windowID {
            windowFrame = WindowList.frame(of: windowID) ?? .zero
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let frame = WindowList.frame(of: windowID) else { return }
                    self.windowFrame = frame
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            windowFrameTimer = timer
            contentFrame = { [weak self] in self?.windowFrame ?? .zero }
        } else {
            let frame = target.sourceRect.map { ScreenGeometry.appKitRect(fromLocal: $0, screenFrame: target.screenFrame) } ?? target.screenFrame
            contentFrame = { frame }
        }
        let filter: KeystrokeFilter? = request.effects.showKeystrokes ? request.effects.keystrokeFilter : nil
        let events = EventRecorder(timeline: timeline, directory: workingDirectory, keystrokeFilter: filter, contentFrame: contentFrame)
        try events.start()
        self.events = events
    }

    private func resolveTarget() async throws -> StreamTarget {
        switch request.target {
        case .display(let id):
            return try await captureService.streamTarget(displayID: id, localRect: nil, includedWindowNumbers: includedWindowNumbers())
        case .area(let displayID, let rect):
            return try await captureService.streamTarget(displayID: displayID, localRect: rect, includedWindowNumbers: includedWindowNumbers())
        case .window(let id):
            return try await captureService.streamTarget(windowID: id)
        }
    }

    /// Includes newly shown own windows (camera bubble, effects) in a display recording.
    public func refreshIncludedWindows() async {
        guard let displayID = streamTarget?.displayID, let screen else { return }
        guard let filter = try? await captureService.updatedDisplayFilter(displayID: displayID, includedWindowNumbers: includedWindowNumbers()) else { return }
        await screen.updateFilter(ContentFilterBox(filter: filter))
    }

    public func pause() {
        guard state == .recording else { return }
        timeline.pause(at: HostClock.now)
        state = .paused
    }

    public func resume() {
        guard state == .paused else { return }
        timeline.resume(at: HostClock.now)
        state = .recording
    }

    /// Stops recording. Instant recordings produce the finished movie in the working directory; studio recordings
    /// produce the project package (the working directory itself).
    public func stop(progress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingResult {
        guard state == .recording || state == .paused, let writer else { throw RecordingError.noFramesCaptured }
        state = .finishing
        healthTimer?.invalidate()
        windowFrameTimer?.invalidate()
        let now = HostClock.now
        timeline.end(at: now)
        microphone?.stop()
        camera?.stopDelivering()
        events?.stop()
        await screen?.stop()
        do {
            let duration = try await finishWriter(writer, at: now)
            var cameraSize: CGSize?
            if let cameraWriter {
                // A camera that delivered nothing (unplugged mid-recording) leaves the project without a camera track.
                if (try? await finishWriter(cameraWriter, at: now)) != nil { cameraSize = cameraWriter.encoding.pixelSize }
            }
            let result: RecordingResult
            if isStudio {
                result = try finishStudio(writer: writer, duration: duration.seconds, cameraSize: cameraSize)
            } else {
                result = try await finishInstant(writer: writer, duration: duration.seconds, progress: progress)
            }
            try? FileManager.default.removeItem(at: workingDirectory.appendingPathComponent(RecordingSessionInfo.fileName))
            self.writer = nil
            cameraWriter = nil
            screen = nil
            microphone = nil
            events = nil
            state = .finished
            logger.notice(
                "Recording finished: \(String(format: "%.1f", duration.seconds), privacy: .public) s, \(writer.statistics.framesDropped) dropped frames")
            return result
        } catch {
            await tearDown(deleteFiles: false)
            state = .failed
            throw error
        }
    }

    private func finishInstant(writer: MovieWriter, duration: Double, progress: (@Sendable (Double) -> Void)?) async throws -> RecordingResult {
        let destination = workingDirectory.appendingPathComponent("Recording.mp4")
        try await MovieFinalizer.finalize(source: writer.url, destination: destination, audioTrackKinds: writer.audioTrackKinds, progress: progress)
        try? FileManager.default.removeItem(at: writer.url)
        return makeResult(url: destination, duration: duration, writer: writer)
    }

    private func finishStudio(writer: MovieWriter, duration: Double, cameraSize: CGSize?) throws -> RecordingResult {
        let target = streamTarget
        let pointsPerPixel = target.map { $0.pointSize.width / max(1, outputSize.width) } ?? 1
        if cameraSize == nil { try? FileManager.default.removeItem(at: workingDirectory.appendingPathComponent("camera.mov")) }
        let manifest = StudioManifest(
            createdAt: createdAt, duration: duration, screenWidth: Int(outputSize.width), screenHeight: Int(outputSize.height),
            pointsPerPixel: Double(pointsPerPixel), frameRate: effectiveFrameRate, hasCamera: cameraSize != nil,
            cameraWidth: cameraSize.map { Int($0.width) }, cameraHeight: cameraSize.map { Int($0.height) }, audioTracks: writer.audioTrackKinds,
            cursors: Array(events?.sprites.values ?? [:].values).sorted { $0.id < $1.id }, isWindow: target?.windowID != nil,
            sourceApplication: sourceApplication)
        var finalManifest = manifest
        finalManifest.hasAlpha = keepsAlpha
        finalManifest.hasDesktopBackground = FileManager.default.fileExists(atPath: workingDirectory.appendingPathComponent("desktop.jpg").path)
        try StudioProject.writeManifest(finalManifest, to: workingDirectory)
        var edit = StudioEdit()
        edit.camera.style = request.cameraStyle
        edit.camera.corner = cameraCorner
        // Studio shows click ripples by default (they can be turned off in the editor); instant uses the live setting.
        edit.cursor.clickRipples = true
        edit.cursor.highlight = request.effects.highlightPointer
        edit.cursor.isVisible = request.showsCursor
        edit.showsKeystrokes = request.effects.showKeystrokes
        let events = (try? StudioProject.readEvents(from: StudioProject.eventsURL(in: workingDirectory))) ?? []
        edit.zoomSegments = ZoomPlanner.plan(events: events, duration: duration)
        if target?.windowID != nil {
            // A window looks best floating on the background with a little more room around it.
            edit.frame.padding = 72
        }
        var project = StudioProject(url: workingDirectory, manifest: finalManifest, edit: edit, events: events)
        if let style = StudioStyleLibrary.shared.defaultStyle {
            // The default style sets the look; what was chosen in the recording controls right before recording
            // (camera shape, pointer, keystrokes) still wins.
            try? StudioStyleLibrary.shared.apply(style, to: &project)
            project.edit.camera.style = request.cameraStyle
            project.edit.camera.corner = cameraCorner
            project.edit.cursor.isVisible = request.showsCursor
            project.edit.showsKeystrokes = request.effects.showKeystrokes
        }
        try project.saveEdit()
        return makeResult(url: workingDirectory, duration: duration, writer: writer)
    }

    private func makeResult(url: URL, duration: Double, writer: MovieWriter) -> RecordingResult {
        RecordingResult(
            fileURL: url, mode: request.mode, duration: duration, pixelWidth: Int(outputSize.width), pixelHeight: Int(outputSize.height),
            codec: effectiveCodec, frameRate: effectiveFrameRate, hasAudio: writer.hasAudio, fileSize: Self.size(of: url),
            droppedFrames: writer.statistics.framesDropped, createdAt: createdAt, sourceApplication: sourceApplication)
    }

    /// Bytes used by a file or package.
    nonisolated static func size(of url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        guard isDirectory.boolValue else { return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = enumerator?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    /// Stops recording and deletes everything that was captured.
    public func cancel() async {
        guard state != .finished, state != .cancelled else { return }
        healthTimer?.invalidate()
        await tearDown(deleteFiles: true)
        state = .cancelled
    }

    private func finishWriter(_ writer: MovieWriter, at hostTime: CMTime) async throws -> CMTime {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CMTime, Error>) in
            queue.async {
                writer.finish(at: hostTime) { result in continuation.resume(with: result) }
            }
        }
    }

    private func tearDown(deleteFiles: Bool) async {
        windowFrameTimer?.invalidate()
        microphone?.stop()
        camera?.stopDelivering()
        events?.stop()
        await screen?.stop()
        let writers = [writer, cameraWriter].compactMap { $0 }
        if !writers.isEmpty {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                queue.async {
                    if deleteFiles { writers.forEach { $0.cancel() } }
                    continuation.resume()
                }
            }
        }
        if deleteFiles { try? FileManager.default.removeItem(at: workingDirectory) }
        writer = nil
        cameraWriter = nil
        screen = nil
        microphone = nil
        events = nil
    }

    private var rawMovieURL: URL { workingDirectory.appendingPathComponent(isStudio ? "screen.mov" : "Capture.mov") }

    // MARK: - Health

    private func startHealthMonitor() {
        healthTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
    }

    private func checkHealth() {
        guard state == .recording || state == .paused else { return }
        if let maximum = request.maximumDuration, elapsed >= maximum {
            autoStop(.maximumDuration)
            return
        }
        if (try? ensureFreeSpace()) == nil {
            onWarning?(.lowDiskSpace)
            autoStop(.lowDiskSpace)
            return
        }
        let dropped = statistics.framesDropped
        if dropped - reportedDrops >= effectiveFrameRate {
            reportedDrops = dropped
            onWarning?(.droppedFrames(dropped))
        }
        let thermal = ProcessInfo.processInfo.thermalState
        if !reducedFrameRate, effectiveFrameRate > 30, thermal == .serious || thermal == .critical {
            reducedFrameRate = true
            Task { await screen?.setFrameRate(30) }
            onWarning?(.reducedFrameRate(30))
        } else if reducedFrameRate, thermal == .nominal || thermal == .fair {
            reducedFrameRate = false
            let rate = effectiveFrameRate
            Task { await screen?.setFrameRate(rate) }
            onWarning?(.restoredFrameRate(rate))
        }
    }

    private func autoStop(_ reason: RecordingAutoStopReason) {
        guard !autoStopped, state == .recording || state == .paused else { return }
        autoStopped = true
        logger.notice("Recording stopped automatically: \(String(describing: reason), privacy: .public)")
        onAutoStop?(reason)
    }

    private func ensureFreeSpace() throws {
        let values = try workingDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values.volumeAvailableCapacityForImportantUsage, available < Self.minimumFreeBytes {
            throw RecordingError.notEnoughDiskSpace
        }
    }
}
