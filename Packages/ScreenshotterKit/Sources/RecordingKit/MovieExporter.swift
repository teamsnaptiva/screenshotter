@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import ExportKit
import UniformTypeIdentifiers

/// File formats recordings can be exported to.
public enum ExportFormat: Codable, Equatable, Hashable, Sendable {
    case mp4(VideoCodec)
    case gif
    /// ProRes 4444 in a QuickTime movie: keeps transparency, for video editors.
    case proRes4444

    public var fileExtension: String {
        switch self {
        case .mp4: "mp4"
        case .gif: "gif"
        case .proRes4444: "mov"
        }
    }

    public var utType: UTType {
        switch self {
        case .mp4: .mpeg4Movie
        case .gif: .gif
        case .proRes4444: .quickTimeMovie
        }
    }
}

/// How a recording is exported.
public struct ExportOptions: Equatable, Sendable {
    public var format: ExportFormat
    public var sizePreset: VideoSizePreset
    public var quality: RecordingQuality
    /// Frames per second of GIF exports.
    public var gifFrameRate: Int
    /// Widest GIF in pixels (GIFs grow quickly with size).
    public var gifMaximumWidth: Int
    public var gifDithering: Bool
    /// Part of an instant recording to export, in seconds; nil exports all of it.
    public var timeRange: ClosedRange<Double>?
    /// Writes .srt and .vtt subtitle files next to a studio export that has captions.
    public var writesSubtitleFiles = true
    /// Adds captions as a subtitle track (players can turn them on) and chapters as a chapter list.
    public var embedsTextTracks = true

    public init(
        format: ExportFormat, sizePreset: VideoSizePreset = .native, quality: RecordingQuality = .high, gifFrameRate: Int = 15,
        gifMaximumWidth: Int = 960, gifDithering: Bool = false, timeRange: ClosedRange<Double>? = nil
    ) {
        self.format = format
        self.sizePreset = sizePreset
        self.quality = quality
        self.gifFrameRate = gifFrameRate
        self.gifMaximumWidth = gifMaximumWidth
        self.gifDithering = gifDithering
        self.timeRange = timeRange
    }

    /// Rough size of a GIF of `seconds` at `pixelSize`, for warning before a huge export. Screen recordings with
    /// frame deltas usually land well below this.
    public static func estimatedGIFBytes(pixelSize: CGSize, seconds: Double, frameRate: Int) -> Int64 {
        Int64(pixelSize.width * pixelSize.height * 0.12 * seconds * Double(frameRate))
    }

    /// Fits `size` within the GIF width limit, keeping even dimensions.
    public func gifSize(for size: CGSize) -> CGSize {
        let factor = min(1, CGFloat(gifMaximumWidth) / max(1, size.width))
        return CGSize(width: max(2, (size.width * factor).rounded()), height: max(2, (size.height * factor).rounded()))
    }
}

/// Exports studio projects and instant recordings to MP4, ProRes 4444 or GIF.
public enum MovieExporter {
    /// Renders an edited studio project.
    public static func export(
        project: StudioProject, options: ExportOptions, to destination: URL, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        var project = project
        if options.format == .proRes4444, project.edit.frame.isEnabled == false {
            // Transparency needs the frame's transparent background to show around a window.
            project.edit.frame.background = .transparent
        }
        let isMP4: Bool
        if case .mp4 = options.format { isMP4 = true } else { isMP4 = false }
        if options.format != .gif { try await AudioEnhancer.prepare(project) }
        let playable = try await StudioPlayable.make(
            project: project, preset: options.format == .gif ? .native : options.sizePreset, yuvOutput: isMP4)
        let reader = try AVAssetReader(asset: playable.composition)
        let videoTracks = try await playable.composition.loadTracks(withMediaType: .video)
        let pixelFormat = isMP4 ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: videoTracks, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
        videoOutput.videoComposition = playable.videoComposition
        videoOutput.alwaysCopiesSampleData = false
        let audioTracks = try await playable.composition.loadTracks(withMediaType: .audio)
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty, options.format != .gif {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmSettings)
            output.audioMix = playable.audioMix
            output.audioTimePitchAlgorithm = .spectral
            audioOutput = output
        }
        let duration = try await playable.composition.load(.duration).seconds
        let timeline = playable.renderer.timeline
        let captions = CaptionBuilder.movieCaptions(project.edit.captions, timeline: timeline)
        var textTracks: [TextTrack] = []
        if options.format != .gif, options.embedsTextTracks {
            if !captions.isEmpty {
                textTracks.append(TextTrack(cues: captions, isChapterList: false, language: project.edit.captionLanguage))
            }
            let chapterTimes = project.edit.chapters.compactMap { chapter in timeline.movieTime(forSourceTime: chapter.time).map { ($0, chapter.title) } }
                .sorted { $0.0 < $1.0 }
            if !chapterTimes.isEmpty {
                var cues: [(start: Double, end: Double, text: String)] = []
                for (index, chapter) in chapterTimes.enumerated() {
                    let end = index + 1 < chapterTimes.count ? chapterTimes[index + 1].0 : duration
                    cues.append((index == 0 ? 0 : chapter.0, end, chapter.1))
                }
                textTracks.append(TextTrack(cues: cues, isChapterList: true, language: project.edit.captionLanguage))
            }
        }
        try await run(
            reader: reader, videoOutput: videoOutput, audioOutput: audioOutput, frameSize: playable.renderer.layout.canvasSize,
            duration: duration, frameRate: project.manifest.frameRate, options: options, destination: destination, progress: progress,
            textTracks: textTracks)
        if options.format != .gif, options.writesSubtitleFiles, !captions.isEmpty {
            let base = destination.deletingPathExtension()
            try CaptionBuilder.srt(captions).write(to: base.appendingPathExtension("srt"), atomically: true, encoding: .utf8)
            try CaptionBuilder.webVTT(captions).write(to: base.appendingPathExtension("vtt"), atomically: true, encoding: .utf8)
        }
    }

    /// Text samples to embed: subtitles, or a chapter list linked to the video.
    struct TextTrack: @unchecked Sendable {
        var cues: [(start: Double, end: Double, text: String)]
        var isChapterList: Bool
        /// BCP 47 language tag, when known.
        var language: String?
    }

    /// Re-encodes an instant recording (or part of it), for GIF exports and trims.
    public static func export(
        movie source: URL, options: ExportOptions, to destination: URL, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw RecordingError.noFramesCaptured }
        let naturalSize = try await videoTrack.load(.naturalSize)
        let nominalRate = try await videoTrack.load(.nominalFrameRate)
        let assetDuration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let range = options.timeRange.map { max(0, $0.lowerBound)...min(assetDuration, $0.upperBound) } ?? 0...assetDuration
        guard range.upperBound > range.lowerBound else { throw RecordingError.noFramesCaptured }
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: range.lowerBound, preferredTimescale: 600), end: CMTime(seconds: range.upperBound, preferredTimescale: 600))
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOutput.alwaysCopiesSampleData = false
        var audioOutput: AVAssetReaderAudioMixOutput?
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        if !audioTracks.isEmpty, options.format != .gif {
            audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmSettings)
        }
        let frameSize = options.format == .gif ? naturalSize : options.sizePreset.fit(naturalSize)
        try await run(
            reader: reader, videoOutput: videoOutput, audioOutput: audioOutput, frameSize: frameSize, duration: range.upperBound - range.lowerBound,
            frameRate: max(1, Int(nominalRate.rounded())), options: options, destination: destination, progress: progress,
            timeOffset: range.lowerBound)
    }

    static var pcmSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
    }

    // MARK: - Pipeline

    private static func run(
        reader: AVAssetReader, videoOutput: AVAssetReaderOutput, audioOutput: AVAssetReaderAudioMixOutput?, frameSize: CGSize, duration: Double,
        frameRate: Int, options: ExportOptions, destination: URL, progress: (@Sendable (Double) -> Void)?, timeOffset: Double = 0,
        textTracks: [TextTrack] = []
    ) async throws {
        guard reader.canAdd(videoOutput) else { throw RecordingError.exportFailed("video") }
        reader.add(videoOutput)
        if let audioOutput, reader.canAdd(audioOutput) { reader.add(audioOutput) }
        try? FileManager.default.removeItem(at: destination)
        let job = ExportJob(reader: reader)
        do {
            try await withTaskCancellationHandler {
                switch options.format {
                case .gif:
                    try await writeGIF(
                        reader: reader, output: videoOutput, frameSize: options.gifSize(for: frameSize), duration: duration, options: options,
                        destination: destination, progress: progress, timeOffset: timeOffset)
                case .mp4(let codec):
                    let encoding = VideoEncoding(
                        pixelSize: evenSize(frameSize), codec: EncoderSupport.effectiveCodec(for: codec), frameRate: frameRate,
                        bitrate: videoBitrate(pixelSize: frameSize, frameRate: frameRate, codec: codec, quality: options.quality))
                    try await writeMovie(
                        reader: reader, videoOutput: videoOutput, audioOutput: audioOutput, videoSettings: encoding.outputSettings, fileType: .mp4,
                        duration: duration, destination: destination, progress: progress, timeOffset: timeOffset, textTracks: textTracks)
                case .proRes4444:
                    let settings: [String: Any] = [
                        AVVideoCodecKey: AVVideoCodecType.proRes4444,
                        AVVideoWidthKey: Int(evenSize(frameSize).width),
                        AVVideoHeightKey: Int(evenSize(frameSize).height),
                    ]
                    try await writeMovie(
                        reader: reader, videoOutput: videoOutput, audioOutput: audioOutput, videoSettings: settings, fileType: .mov, duration: duration,
                        destination: destination, progress: progress, timeOffset: timeOffset, textTracks: textTracks)
                }
            } onCancel: {
                job.cancel()
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        }
        progress?(1)
    }

    private final class ExportJob: @unchecked Sendable {
        let reader: AVAssetReader
        init(reader: AVAssetReader) { self.reader = reader }
        func cancel() { reader.cancelReading() }
    }

    private static func evenSize(_ size: CGSize) -> CGSize {
        CGSize(width: max(2, CGFloat(Int(size.width) & ~1)), height: max(2, CGFloat(Int(size.height) & ~1)))
    }

    private static func writeMovie(
        reader: AVAssetReader, videoOutput: AVAssetReaderOutput, audioOutput: AVAssetReaderAudioMixOutput?, videoSettings: [String: Any],
        fileType: AVFileType, duration: Double, destination: URL, progress: (@Sendable (Double) -> Void)?, timeOffset: Double,
        textTracks: [TextTrack] = []
    ) async throws {
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = fileType == .mp4
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw RecordingError.exportFailed("video settings") }
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }
        var textInputs: [(input: AVAssetWriterInput, samples: [CMSampleBuffer])] = []
        if let format = TimedText.formatDescription() {
            for track in textTracks {
                let input = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: format)
                input.expectsMediaDataInRealTime = false
                // Subtitles start off (players offer them); a chapter list is never shown as text.
                input.marksOutputTrackAsEnabled = false
                if let language = track.language {
                    let locale = Locale(identifier: language)
                    input.languageCode = locale.language.languageCode?.identifier(.alpha3)
                    input.extendedLanguageTag = locale.identifier(.bcp47)
                }
                guard writer.canAdd(input) else { continue }
                writer.add(input)
                if track.isChapterList, videoInput.canAddTrackAssociation(withTrackOf: input, type: AVAssetTrack.AssociationType.chapterList.rawValue) {
                    videoInput.addTrackAssociation(withTrackOf: input, type: AVAssetTrack.AssociationType.chapterList.rawValue)
                }
                textInputs.append((input, TimedText.samples(for: track.cues, duration: duration, format: format)))
            }
        }
        guard reader.startReading() else { throw RecordingError.exportFailed(reader.error?.localizedDescription ?? "read") }
        guard writer.startWriting() else { throw RecordingError.exportFailed(writer.error?.localizedDescription ?? "write") }
        let start = CMTime(seconds: timeOffset, preferredTimescale: 600)
        writer.startSession(atSourceTime: start)
        let state = PipeState(reader: reader, writer: writer)
        // Text samples are ready up front; feed them alongside the video so the writer can interleave.
        let textBoxes = textInputs.map { (UncheckedInput(input: $0.input), SampleList(samples: $0.samples)) }
        async let text: Void = withTaskGroup(of: Void.self) { group in
            for (input, list) in textBoxes {
                group.addTask { await pipe(samples: list, input: input) }
            }
        }
        let videoOutputBox = UncheckedOutput(output: videoOutput)
        let videoInputBox = UncheckedInput(input: videoInput)
        async let video: Void = pipe(output: videoOutputBox, input: videoInputBox, state: state) { time in
            progress?(min(0.99, max(0, (time.seconds - timeOffset) / max(0.001, duration))))
        }
        if let audioOutput, let audioInput {
            await pipe(output: UncheckedOutput(output: audioOutput), input: UncheckedInput(input: audioInput), state: state, onTime: nil)
        }
        await video
        await text
        if reader.status == .failed || reader.status == .cancelled {
            writer.cancelWriting()
            throw reader.status == .cancelled
                ? CancellationError() : RecordingError.exportFailed("reading: \(reader.error.map(String.init(describing:)) ?? "unknown")")
        }
        if writer.status == .failed {
            throw RecordingError.exportFailed("writing: \(writer.error.map(String.init(describing:)) ?? "unknown")")
        }
        // Every track ends with the video: AAC packets and time-pitch processing can run a little past it.
        writer.endSession(atSourceTime: start + CMTime(seconds: duration, preferredTimescale: 600))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else { throw RecordingError.exportFailed(writer.error?.localizedDescription ?? "finish") }
    }

    private final class PipeState: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        init(reader: AVAssetReader, writer: AVAssetWriter) {
            self.reader = reader
            self.writer = writer
        }
    }

    private final class PipeFlag: @unchecked Sendable {
        var finished = false
    }

    private static func pipe(output: UncheckedOutput, input: UncheckedInput, state: PipeState, onTime: (@Sendable (CMTime) -> Void)?) async {
        let queue = DispatchQueue(label: "dev.screenshotter.export.pipe", qos: .userInitiated)
        let box = (output: output, input: input)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let flag = PipeFlag()
            box.input.input.requestMediaDataWhenReady(on: queue) {
                guard !flag.finished else { return }
                while box.input.input.isReadyForMoreMediaData {
                    guard state.reader.status == .reading, state.writer.status == .writing, let sample = box.output.output.copyNextSampleBuffer() else {
                        flag.finished = true
                        box.input.input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    if !box.input.input.append(sample) {
                        flag.finished = true
                        box.input.input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    onTime?(CMSampleBufferGetPresentationTimeStamp(sample))
                }
            }
        }
    }

    private struct UncheckedOutput: @unchecked Sendable { let output: AVAssetReaderOutput }

    private struct SampleList: @unchecked Sendable { let samples: [CMSampleBuffer] }

    private final class SampleCursor: @unchecked Sendable {
        var index = 0
    }

    /// Appends prepared samples whenever the input is ready.
    private static func pipe(samples: SampleList, input: UncheckedInput) async {
        let queue = DispatchQueue(label: "dev.screenshotter.export.text", qos: .userInitiated)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let cursor = SampleCursor()
            input.input.requestMediaDataWhenReady(on: queue) {
                guard cursor.index <= samples.samples.count else { return }
                while input.input.isReadyForMoreMediaData {
                    guard cursor.index < samples.samples.count, input.input.append(samples.samples[cursor.index]) else {
                        cursor.index = samples.samples.count + 1
                        input.input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    cursor.index += 1
                }
            }
        }
    }
    private struct UncheckedInput: @unchecked Sendable { let input: AVAssetWriterInput }

    private static func writeGIF(
        reader: AVAssetReader, output: AVAssetReaderOutput, frameSize: CGSize, duration: Double, options: ExportOptions, destination: URL,
        progress: (@Sendable (Double) -> Void)?, timeOffset: Double
    ) async throws {
        let box = UncheckedOutput(output: output)
        let readerBox = ExportJob(reader: reader)
        try await Task.detached(priority: .userInitiated) {
            let reader = readerBox.reader
            guard reader.startReading() else { throw RecordingError.exportFailed(reader.error?.localizedDescription ?? "read") }
            let encoder = try GIFEncoder(
                url: destination, width: Int(frameSize.width), height: Int(frameSize.height), options: .init(dithering: options.gifDithering))
            let interval = 1 / Double(max(1, options.gifFrameRate))
            var nextTime = timeOffset
            var lastImage: CGImage?
            var lastTime = timeOffset
            let context = CIContext(options: [.cacheIntermediates: false])
            while let sample = box.output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard time + 0.0001 >= nextTime, let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let image = CIImage(cvPixelBuffer: buffer)
                guard let cgImage = context.createCGImage(image, from: image.extent) else { continue }
                if let lastImage { try encoder.add(lastImage, delay: time - lastTime) }
                lastImage = cgImage
                lastTime = time
                nextTime += interval
                while nextTime <= time { nextTime += interval }
                progress?(min(0.99, (time - timeOffset) / max(0.001, duration)))
            }
            if reader.status == .failed { throw RecordingError.exportFailed(reader.error?.localizedDescription ?? "read") }
            if reader.status == .cancelled { throw CancellationError() }
            if let lastImage { try encoder.add(lastImage, delay: max(interval, timeOffset + duration - lastTime)) }
            guard encoder.frameCount > 0 || lastImage != nil else { throw RecordingError.noFramesCaptured }
            try encoder.finish()
        }.value
    }
}
