@preconcurrency import AVFoundation
import CoreImage
import CoreMedia

/// Tells the compositor how to draw one stretch of the edited movie.
final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let renderer: StudioRenderer
    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?

    init(timeRange: CMTimeRange, renderer: StudioRenderer, screenTrackID: CMPersistentTrackID, cameraTrackID: CMPersistentTrackID?) {
        self.timeRange = timeRange
        self.renderer = renderer
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        var ids = [NSNumber(value: screenTrackID)]
        if let cameraTrackID { ids.append(NSNumber(value: cameraTrackID)) }
        requiredSourceTrackIDs = ids
    }
}

/// Renders studio frames for playback and export through `StudioRenderer`.
class StudioCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// Builds frames in order; finished GPU work is awaited on `completionQueue` so frames overlap.
    private let queue = DispatchQueue(label: "dev.screenshotter.studio.compositor", qos: .userInitiated)
    private let completionQueue = DispatchQueue(label: "dev.screenshotter.studio.compositor.done", qos: .userInitiated, attributes: .concurrent)
    /// At most this many frames are on the GPU at once.
    private let inFlight = DispatchSemaphore(value: 3)

    /// Source frames; recordings with transparency need BGRA so their alpha survives decoding.
    class var sourcePixelFormats: [OSType] { [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA] }

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: Self.sourcePixelFormats,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    /// Output frames; subclasses choose YUV for video encoders or BGRA when transparency must survive.
    class var outputPixelFormat: OSType { kCVPixelFormatType_32BGRA }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: Self.outputPixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
        ]
    }

    let supportsWideColorSourceFrames = false

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let box = RequestBox(request: request)
        queue.async {
            let request = box.request
            guard let instruction = request.videoCompositionInstruction as? StudioInstruction else {
                request.finish(with: NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue))
                return
            }
            guard let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: AVFoundationErrorDomain, code: AVError.Code.outOfMemory.rawValue))
                return
            }
            let screen = request.sourceFrame(byTrackID: instruction.screenTrackID)
            let camera = instruction.cameraTrackID.flatMap { request.sourceFrame(byTrackID: $0) }
            let renderer = instruction.renderer
            self.inFlight.wait()
            guard let task = renderer.startRendering(screen: screen, camera: camera, at: request.compositionTime.seconds, into: output) else {
                self.inFlight.signal()
                request.finish(with: NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue))
                return
            }
            let job = RenderJob(task: task, output: output)
            self.completionQueue.async {
                _ = try? job.task.waitUntilCompleted()
                self.inFlight.signal()
                box.request.finish(withComposedVideoFrame: job.output)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        queue.sync {}
    }

    private struct RequestBox: @unchecked Sendable {
        let request: AVAsynchronousVideoCompositionRequest
    }

    private struct RenderJob: @unchecked Sendable {
        let task: CIRenderTask
        let output: CVPixelBuffer
    }
}

/// Renders straight into 4:2:0 YUV, the encoder's own format, so MP4 exports skip a colour conversion per frame.
final class StudioYUVCompositor: StudioCompositor, @unchecked Sendable {
    override class var outputPixelFormat: OSType { kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange }
}

/// For window recordings with transparency: decodes to BGRA and keeps alpha in the output.
final class StudioAlphaCompositor: StudioCompositor, @unchecked Sendable {
    override class var sourcePixelFormats: [OSType] { [kCVPixelFormatType_32BGRA] }
}

/// For window recordings with transparency exported to MP4.
final class StudioAlphaYUVCompositor: StudioCompositor, @unchecked Sendable {
    override class var sourcePixelFormats: [OSType] { [kCVPixelFormatType_32BGRA] }
    override class var outputPixelFormat: OSType { kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange }
}

/// An edited studio project assembled for playback or export.
public struct StudioPlayable: @unchecked Sendable {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    public let audioMix: AVAudioMix?
    public let renderer: StudioRenderer

    /// Builds the edited movie (trims, cuts, speed changes, title cards) and its video composition.
    ///
    /// - Parameters:
    ///   - frameRate: output frame rate; nil uses the recording's.
    ///   - yuvOutput: renders frames in the video encoder's format (MP4 exports); false keeps alpha (ProRes, GIF, preview).
    public static func make(
        project: StudioProject, preset: VideoSizePreset = .native, maximumSize: CGSize? = nil, frameRate: Int? = nil, yuvOutput: Bool = false
    ) async throws -> StudioPlayable {
        // Assets must outlive the composition building: their tracks are only valid while they exist.
        var assets: [AVURLAsset] = []
        func load(_ url: URL, _ type: AVMediaType) async throws -> [AVAssetTrack] {
            let asset = AVURLAsset(url: url)
            assets.append(asset)
            return try await asset.loadTracks(withMediaType: type).sorted { $0.trackID < $1.trackID }
        }
        guard let screenTrack = try await load(project.screenMovieURL, .video).first else { throw RecordingError.noFramesCaptured }
        let screenEnd = try await screenTrack.load(.timeRange).end
        // The movie can be a little shorter than the manifest says (frames lost when a recording was cut short); the
        // timeline follows the movie so cards and the end of the recording line up.
        var project = project
        if screenEnd.seconds > 0, screenEnd.seconds < project.manifest.duration {
            project.manifest.duration = screenEnd.seconds
        }
        let renderer = StudioRenderer(project: project, preset: preset, maximumSize: maximumSize)
        let timeline = renderer.timeline
        guard !timeline.pieces.isEmpty else { throw RecordingError.noFramesCaptured }
        let recordedAudio = try await load(project.screenMovieURL, .audio)
        // Processed audio replaces the recorded track when it is turned on and ready.
        var audioSources: [(track: AVAssetTrack, kind: AudioTrackKind?)] = []
        for (index, track) in recordedAudio.enumerated() {
            let kind = index < project.manifest.audioTracks.count ? project.manifest.audioTracks[index] : nil
            var source = track
            if let processedURL = AudioEnhancer.processedURL(for: kind, project: project), FileManager.default.fileExists(atPath: processedURL.path),
                let processed = try await load(processedURL, .audio).first
            {
                source = processed
            }
            audioSources.append((source, kind))
        }
        var cameraTrack: AVAssetTrack?
        if project.manifest.hasCamera, FileManager.default.fileExists(atPath: project.cameraMovieURL.path) {
            cameraTrack = try await load(project.cameraMovieURL, .video).first
        }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecordingError.exportFailed("composition")
        }
        let compositionCamera = cameraTrack != nil ? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        let compositionAudio = audioSources.map { _ in composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
        let cameraEnd = try await cameraTrack?.load(.timeRange).end ?? .zero
        var audioEnds: [CMTime] = []
        for source in audioSources { audioEnds.append(try await source.track.load(.timeRange).end) }

        let timescale: CMTimeScale = 60_000
        var cursor = CMTime.zero
        for piece in timeline.pieces {
            let start = CMTime(seconds: piece.sourceStart, preferredTimescale: timescale)
            let end = CMTimeMinimum(CMTime(seconds: piece.sourceEnd, preferredTimescale: timescale), screenEnd)
            guard end > start else { continue }
            let source = CMTimeRange(start: start, end: end)
            try videoTrack.insertTimeRange(source, of: screenTrack, at: cursor)
            for (index, audio) in audioSources.enumerated() {
                guard let target = compositionAudio[index] else { continue }
                let clipped = source.intersection(CMTimeRange(start: .zero, end: audioEnds[index]))
                if clipped.duration > .zero { try target.insertTimeRange(clipped, of: audio.track, at: cursor + (clipped.start - start)) }
            }
            if let cameraTrack, let compositionCamera {
                let clipped = source.intersection(CMTimeRange(start: .zero, end: cameraEnd))
                if clipped.duration > .zero { try compositionCamera.insertTimeRange(clipped, of: cameraTrack, at: cursor + (clipped.start - start)) }
            }
            var placed = source.duration
            if abs(piece.rate - 1) > 0.001 {
                // Every track of this stretch plays faster or slower together.
                let scaled = CMTime(seconds: source.duration.seconds / piece.rate, preferredTimescale: timescale)
                composition.scaleTimeRange(CMTimeRange(start: cursor, duration: source.duration), toDuration: scaled)
                placed = scaled
            }
            cursor = cursor + placed
        }
        guard cursor > .zero else { throw RecordingError.noFramesCaptured }
        // Title cards are empty time that the renderer fills.
        if timeline.outroDuration > 0 {
            composition.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: CMTime(seconds: timeline.outroDuration, preferredTimescale: timescale)))
        }
        if timeline.introDuration > 0 {
            composition.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: timeline.introDuration, preferredTimescale: timescale)))
        }
        withExtendedLifetime(assets) {}
        // The instruction covers exactly what was built (per-piece rounding and scaling can differ from the timeline by
        // a few ticks).
        let total = composition.duration

        let videoComposition = AVMutableVideoComposition()
        let alpha = project.manifest.hasAlpha
        videoComposition.customVideoCompositorClass =
            switch (alpha, yuvOutput) {
            case (false, false): StudioCompositor.self
            case (false, true): StudioYUVCompositor.self
            case (true, false): StudioAlphaCompositor.self
            case (true, true): StudioAlphaYUVCompositor.self
            }
        videoComposition.renderSize = renderer.layout.canvasSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate ?? project.manifest.frameRate))
        videoComposition.instructions = [
            StudioInstruction(
                timeRange: CMTimeRange(start: .zero, duration: total), renderer: renderer, screenTrackID: videoTrack.trackID,
                cameraTrackID: compositionCamera?.trackID)
        ]

        var audioMix: AVAudioMix?
        if !audioSources.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = compositionAudio.enumerated().compactMap { index, track in
                guard let track else { return nil }
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(audioSources[index].kind == .microphone ? project.edit.microphoneVolume : project.edit.systemVolume, at: .zero)
                // Sped-up and slowed-down stretches keep the voice's pitch.
                parameters.audioTimePitchAlgorithm = .spectral
                return parameters
            }
            audioMix = mix
        }
        return StudioPlayable(composition: composition, videoComposition: videoComposition, audioMix: audioMix, renderer: renderer)
    }

    /// The same movie drawn with a new look, or nil when `project`'s edit changes more than how frames are drawn.
    ///
    /// Typing a card title, picking a background or moving an overlay keeps the assembled tracks, so the preview can
    /// swap in a new video composition instead of rebuilding (and reloading) the whole movie. Changes to the timing,
    /// audio or canvas size need `make` again.
    public func restyled(for project: StudioProject, maximumSize: CGSize? = nil) -> StudioPlayable? {
        let old = renderer.edit
        let new = project.edit
        guard new.audio == old.audio, new.microphoneVolume == old.microphoneVolume, new.systemVolume == old.systemVolume else { return nil }
        // The movie may be shorter than the manifest says; keep the duration `make` settled on.
        var project = project
        project.manifest.duration = renderer.manifest.duration
        let restyled = StudioRenderer(project: project, maximumSize: maximumSize)
        guard restyled.timeline == renderer.timeline, restyled.layout.canvasSize == renderer.layout.canvasSize,
            let instruction = videoComposition.instructions.first as? StudioInstruction,
            let copy = videoComposition.mutableCopy() as? AVMutableVideoComposition
        else { return nil }
        copy.instructions = [
            StudioInstruction(
                timeRange: instruction.timeRange, renderer: restyled, screenTrackID: instruction.screenTrackID,
                cameraTrackID: instruction.cameraTrackID)
        ]
        return StudioPlayable(composition: composition, videoComposition: copy, audioMix: audioMix, renderer: restyled)
    }
}
