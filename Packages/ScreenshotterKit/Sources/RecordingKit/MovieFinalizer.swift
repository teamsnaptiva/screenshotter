@preconcurrency import AVFoundation
import CoreMedia
import ImageIO

/// Turns a raw recording into the movie people share: the video is copied untouched (no re-encode) and every audio
/// track is mixed into one AAC track, so players that only play the first audio track still play everything.
public enum MovieFinalizer {
    /// Relative volumes of the recorded audio tracks.
    public struct Mix: Equatable, Sendable {
        public var system: Float
        public var microphone: Float

        public init(system: Float = 1, microphone: Float = 1) {
            self.system = system
            self.microphone = microphone
        }
    }

    /// Writes `source` to `destination` as an MP4 (or MOV when the extension says so), optionally limited to `timeRange`.
    ///
    /// With a time range the video is still copied, so the cut snaps to the nearest earlier keyframe (at most two
    /// seconds earlier); `exactTrim` re-encodes the video instead to cut on the exact frame.
    public static func finalize(
        source: URL, destination: URL, audioTrackKinds: [AudioTrackKind] = [], mix: Mix = Mix(), timeRange: CMTimeRange? = nil, exactTrim: Bool = false,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let asset = AVURLAsset(url: source)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let videoTrack = videoTracks.first else { throw RecordingError.noFramesCaptured }
        let assetDuration = try await asset.load(.duration)
        let range = timeRange.map { $0.intersection(CMTimeRange(start: .zero, duration: assetDuration)) } ?? CMTimeRange(start: .zero, duration: assetDuration)
        guard range.duration > .zero else { throw RecordingError.noFramesCaptured }

        let formatDescriptions = try await videoTrack.load(.formatDescriptions)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let frameRate = try await videoTrack.load(.nominalFrameRate)
        let estimatedBitrate = try await videoTrack.load(.estimatedDataRate)

        try? FileManager.default.removeItem(at: destination)
        let fileType: AVFileType = destination.pathExtension.lowercased() == "mov" ? .mov : .mp4
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range

        let reencodeVideo = exactTrim && timeRange != nil
        let videoOutput: AVAssetReaderTrackOutput
        let videoInput: AVAssetWriterInput
        if reencodeVideo {
            videoOutput = AVAssetReaderTrackOutput(
                track: videoTrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            let codec: VideoCodec = formatDescriptions.first.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC } == true ? .hevc : .h264
            let encoding = VideoEncoding(
                pixelSize: naturalSize, codec: codec, frameRate: max(1, Int(frameRate.rounded())), bitrate: max(1_000_000, Int(estimatedBitrate)))
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: encoding.outputSettings)
        } else {
            videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formatDescriptions.first)
        }
        videoOutput.alwaysCopiesSampleData = false
        videoInput.expectsMediaDataInRealTime = false
        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else { throw RecordingError.exportFailed("video track") }
        reader.add(videoOutput)
        writer.add(videoInput)

        var audioPair: (AVAssetReaderAudioMixOutput, AVAssetWriterInput)?
        if !audioTracks.isEmpty {
            let pcm: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcm)
            output.audioMix = audioMix(for: audioTracks, kinds: audioTrackKinds, mix: mix)
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { throw RecordingError.exportFailed("audio track") }
            reader.add(output)
            writer.add(input)
            audioPair = (output, input)
        }

        guard reader.startReading() else { throw RecordingError.exportFailed(reader.error?.localizedDescription ?? "read") }
        guard writer.startWriting() else { throw RecordingError.exportFailed(writer.error?.localizedDescription ?? "write") }
        writer.startSession(atSourceTime: range.start)

        let total = range.duration.seconds
        let start = range.start
        let box = PumpBox(reader: reader, writer: writer)
        let videoPair = UncheckedPair(output: videoOutput, input: videoInput)
        async let video: Void = pump(videoPair, queueLabel: "video", box: box) { time in
            guard total > 0 else { return }
            progress?(min(1, max(0, (time - start).seconds / total)))
        }
        if let audioPair {
            await pump(UncheckedPair(output: audioPair.0, input: audioPair.1), queueLabel: "audio", box: box, onTime: nil)
        }
        await video

        if reader.status == .failed {
            writer.cancelWriting()
            throw RecordingError.exportFailed(reader.error?.localizedDescription ?? "read")
        }
        writer.endSession(atSourceTime: range.end)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw RecordingError.exportFailed(writer.error?.localizedDescription ?? "finish")
        }
        progress?(1)
    }

    /// Volumes per track. `kinds` lists the tracks in the order the recording wrote them; unknown tracks play at full volume.
    private static func audioMix(for tracks: [AVAssetTrack], kinds: [AudioTrackKind], mix: Mix) -> AVAudioMix {
        let audioMix = AVMutableAudioMix()
        let ordered = tracks.sorted { $0.trackID < $1.trackID }
        audioMix.inputParameters = ordered.enumerated().map { index, track in
            let parameter = AVMutableAudioMixInputParameters(track: track)
            let volume: Float
            switch index < kinds.count ? kinds[index] : nil {
            case .system: volume = mix.system
            case .microphone: volume = mix.microphone
            case nil: volume = 1
            }
            parameter.setVolume(volume, at: .zero)
            return parameter
        }
        return audioMix
    }

    /// Reader and writer shared by the pumps; both are only touched through their thread-safe API.
    private final class PumpBox: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        init(reader: AVAssetReader, writer: AVAssetWriter) {
            self.reader = reader
            self.writer = writer
        }
    }

    private static func pump(_ pair: UncheckedPair, queueLabel: String, box: PumpBox, onTime: (@Sendable (CMTime) -> Void)?) async {
        let queue = DispatchQueue(label: "dev.screenshotter.finalize.\(queueLabel)", qos: .userInitiated)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Only touched on `queue`, which runs the callbacks serially.
            let state = PumpState()
            pair.input.requestMediaDataWhenReady(on: queue) {
                guard !state.finished else { return }
                while pair.input.isReadyForMoreMediaData {
                    guard box.reader.status == .reading, box.writer.status == .writing, let sample = pair.output.copyNextSampleBuffer() else {
                        state.finished = true
                        pair.input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    if !pair.input.append(sample) {
                        state.finished = true
                        pair.input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    onTime?(CMSampleBufferGetPresentationTimeStamp(sample))
                }
            }
        }
    }

    private final class PumpState: @unchecked Sendable {
        var finished = false
    }

    private struct UncheckedPair: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
    }

    /// A still frame of a movie near `time`, for thumbnails.
    public static func posterFrame(of url: URL, at time: Double = 0.5, maximumPixelSize: CGFloat = 1600) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        let seconds = min(time, max(0, duration - 0.05))
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }
}
