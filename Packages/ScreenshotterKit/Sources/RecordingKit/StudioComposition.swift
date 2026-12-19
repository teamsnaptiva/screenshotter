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

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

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
            let sourceTime = renderer.sourceTime(forEditedTime: request.compositionTime.seconds)
            self.inFlight.wait()
            guard let task = renderer.startRendering(screen: screen, camera: camera, at: sourceTime, into: output) else {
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

/// An edited studio project assembled for playback or export.
public struct StudioPlayable: @unchecked Sendable {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    public let audioMix: AVAudioMix?
    public let renderer: StudioRenderer

    /// Builds the edited timeline (trim and cuts) and its video composition.
    ///
    /// - Parameters:
    ///   - frameRate: output frame rate; nil uses the recording's.
    ///   - yuvOutput: renders frames in the video encoder's format (MP4 exports); false keeps alpha (ProRes, GIF, preview).
    public static func make(
        project: StudioProject, preset: VideoSizePreset = .native, maximumSize: CGSize? = nil, frameRate: Int? = nil, yuvOutput: Bool = false
    ) async throws -> StudioPlayable {
        let renderer = StudioRenderer(project: project, preset: preset, maximumSize: maximumSize)
        let screenAsset = AVURLAsset(url: project.screenMovieURL)
        guard let screenTrack = try await screenAsset.loadTracks(withMediaType: .video).first else { throw RecordingError.noFramesCaptured }
        let audioTracks = try await screenAsset.loadTracks(withMediaType: .audio).sorted { $0.trackID < $1.trackID }
        var cameraTrack: AVAssetTrack?
        var cameraDuration = CMTime.zero
        // The asset must outlive the composition building: its tracks are only valid while it exists.
        var cameraAsset: AVURLAsset?
        if project.manifest.hasCamera, FileManager.default.fileExists(atPath: project.cameraMovieURL.path) {
            let asset = AVURLAsset(url: project.cameraMovieURL)
            cameraAsset = asset
            cameraTrack = try await asset.loadTracks(withMediaType: .video).first
            cameraDuration = try await asset.load(.duration)
        }
        let screenDuration = try await screenAsset.load(.duration)

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecordingError.exportFailed("composition")
        }
        let compositionCamera = cameraTrack != nil ? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        let compositionAudio = audioTracks.map { _ in composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }

        var cursor = CMTime.zero
        let timescale: CMTimeScale = 600
        for range in renderer.keptRanges {
            let start = CMTime(seconds: range.lowerBound, preferredTimescale: timescale)
            let end = CMTimeMinimum(CMTime(seconds: range.upperBound, preferredTimescale: timescale), screenDuration)
            guard end > start else { continue }
            let source = CMTimeRange(start: start, end: end)
            try videoTrack.insertTimeRange(source, of: screenTrack, at: cursor)
            for (index, audio) in audioTracks.enumerated() {
                guard let target = compositionAudio[index] else { continue }
                let audioDuration = try await audio.load(.timeRange).end
                let clipped = source.intersection(CMTimeRange(start: .zero, end: audioDuration))
                if clipped.duration > .zero { try target.insertTimeRange(clipped, of: audio, at: cursor + (clipped.start - start)) }
            }
            if let cameraTrack, let compositionCamera {
                let clipped = source.intersection(CMTimeRange(start: .zero, end: cameraDuration))
                if clipped.duration > .zero { try compositionCamera.insertTimeRange(clipped, of: cameraTrack, at: cursor + (clipped.start - start)) }
            }
            cursor = cursor + source.duration
        }
        guard cursor > .zero else { throw RecordingError.noFramesCaptured }
        withExtendedLifetime(cameraAsset) {}
        withExtendedLifetime(screenAsset) {}

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = yuvOutput ? StudioYUVCompositor.self : StudioCompositor.self
        videoComposition.renderSize = renderer.layout.canvasSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate ?? project.manifest.frameRate))
        videoComposition.instructions = [
            StudioInstruction(
                timeRange: CMTimeRange(start: .zero, duration: cursor), renderer: renderer, screenTrackID: videoTrack.trackID,
                cameraTrackID: compositionCamera?.trackID)
        ]

        var audioMix: AVAudioMix?
        if !audioTracks.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = compositionAudio.enumerated().compactMap { index, track in
                guard let track else { return nil }
                let parameters = AVMutableAudioMixInputParameters(track: track)
                let kind = index < project.manifest.audioTracks.count ? project.manifest.audioTracks[index] : nil
                parameters.setVolume(kind == .microphone ? project.edit.microphoneVolume : project.edit.systemVolume, at: .zero)
                return parameters
            }
            audioMix = mix
        }
        return StudioPlayable(composition: composition, videoComposition: videoComposition, audioMix: audioMix, renderer: renderer)
    }
}
