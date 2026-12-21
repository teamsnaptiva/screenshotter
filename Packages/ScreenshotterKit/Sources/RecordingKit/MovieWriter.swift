@preconcurrency import AVFoundation
import CoreMedia
import OSLog
import VideoToolbox
import os

/// An audio track recorded next to the screen.
public enum AudioTrackKind: String, Codable, CaseIterable, Sendable {
    case system
    case microphone
}

/// Format of an audio source, known before recording starts.
public struct AudioSourceFormat: Equatable, Sendable {
    public var sampleRate: Double
    public var channels: Int

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

/// Video encoding parameters of a recording.
public struct VideoEncoding: Equatable, Sendable {
    public var pixelSize: CGSize
    public var codec: VideoCodec
    public var frameRate: Int
    public var bitrate: Int
    /// Keeps transparency: HEVC with alpha on Macs with an HEVC encoder, ProRes 4444 otherwise. Needs BGRA frames.
    public var keepsAlpha: Bool

    public init(pixelSize: CGSize, codec: VideoCodec, frameRate: Int, bitrate: Int, keepsAlpha: Bool = false) {
        self.pixelSize = pixelSize
        self.codec = codec
        self.frameRate = frameRate
        self.bitrate = bitrate
        self.keepsAlpha = keepsAlpha
    }

    /// `AVAssetWriterInput` output settings for these parameters.
    var outputSettings: [String: Any] {
        if keepsAlpha {
            guard EncoderSupport.hasHardwareEncoder(for: .hevc) else {
                return [AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: Int(pixelSize.width), AVVideoHeightKey: Int(pixelSize.height)]
            }
            return [
                AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
                AVVideoWidthKey: Int(pixelSize.width),
                AVVideoHeightKey: Int(pixelSize.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: frameRate,
                    AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
                    AVVideoAllowFrameReorderingKey: false,
                    kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.9,
                ] as [String: Any],
            ]
        }
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
            AVVideoAllowFrameReorderingKey: false,
        ]
        switch codec {
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        case .hevc:
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }
        return [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(pixelSize.width),
            AVVideoHeightKey: Int(pixelSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
    }
}

/// Live statistics of a recording, readable from any thread.
public struct RecordingStatistics: Equatable, Sendable {
    public var framesWritten = 0
    public var framesDropped = 0
    public var audioSamplesDropped = 0
    /// Movie time of the latest written video frame, in seconds.
    public var lastFrameTime: Double = 0

    public init() {}
}

/// Errors from recording and finishing movies.
public enum RecordingError: LocalizedError, Equatable {
    case writerFailed(String)
    case noFramesCaptured
    case permissionDenied(String)
    case deviceUnavailable(String)
    case notEnoughDiskSpace
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .writerFailed(let reason): "The recording could not be written: \(reason)"
        case .noFramesCaptured: "Nothing was recorded."
        case .permissionDenied(let device): "Access to the \(device) was denied."
        case .deviceUnavailable(let device): "The \(device) is not available."
        case .notEnoughDiskSpace: "There is not enough free disk space to keep recording."
        case .exportFailed(let reason): "The movie could not be exported: \(reason)"
        }
    }
}

/// Writes a video track and up to two audio tracks into a QuickTime movie in real time.
///
/// Every method must be called on `queue`; the sources deliver their samples there. Several writers of one recording
/// (screen and camera) share a `SharedTimeline`, so pauses cut every track at the same moment. Only the writer that
/// `drivesTimeline` anchors it with its first frame; the others start writing once it has started.
public final class MovieWriter: @unchecked Sendable {
    public let url: URL
    public let queue: DispatchQueue
    public let encoding: VideoEncoding

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private var audioInputs: [AudioTrackKind: AVAssetWriterInput] = [:]
    private let timeline: SharedTimeline
    private let drivesTimeline: Bool
    private var sessionStarted = false
    private var lastVideoPresentationTime: CMTime?
    private let stats = OSAllocatedUnfairLock(initialState: RecordingStatistics())
    private let logger = Logger(subsystem: "dev.screenshotter.RecordingKit", category: "MovieWriter")

    /// Creates a writer. `audio` lists the audio tracks to record with their source formats.
    public init(
        url: URL, encoding: VideoEncoding, audio: [AudioTrackKind: AudioSourceFormat], queue: DispatchQueue, timeline: SharedTimeline,
        drivesTimeline: Bool = true
    ) throws {
        self.url = url
        self.queue = queue
        self.encoding = encoding
        self.timeline = timeline
        self.drivesTimeline = drivesTimeline
        try? FileManager.default.removeItem(at: url)
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        } catch {
            throw RecordingError.writerFailed(error.localizedDescription)
        }
        // Fragments keep everything but the last two seconds playable if the app or the Mac stops unexpectedly.
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        writer.shouldOptimizeForNetworkUse = false

        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: encoding.outputSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw RecordingError.writerFailed("video track") }
        writer.add(videoInput)

        for kind in AudioTrackKind.allCases {
            guard let format = audio[kind] else { continue }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: max(1, min(2, format.channels)),
                AVEncoderBitRateKey: format.channels > 1 ? 160_000 : 96_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingError.writerFailed("\(kind.rawValue) audio track") }
            writer.add(input)
            audioInputs[kind] = input
        }
        guard writer.startWriting() else {
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? "start")
        }
    }

    public var statistics: RecordingStatistics { stats.withLock { $0 } }

    public var hasAudio: Bool { !audioInputs.isEmpty }

    /// The audio tracks in the order they appear in the file.
    public var audioTrackKinds: [AudioTrackKind] { AudioTrackKind.allCases.filter { audioInputs[$0] != nil } }

    /// Appends a video frame stamped on the host clock.
    public func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard writer.status == .writing else { return }
        let hostTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard hostTime.isValid else { return }
        if drivesTimeline {
            guard timeline.startIfNeeded(at: hostTime) else { return }
        } else if !timeline.hasStarted {
            return
        }
        guard let movieTime = timeline.movieTime(forHostTime: hostTime) else { return }
        if let last = lastVideoPresentationTime, movieTime <= last { return }
        if !sessionStarted {
            writer.startSession(atSourceTime: .zero)
            sessionStarted = true
        }
        guard videoInput.isReadyForMoreMediaData else {
            stats.withLock { $0.framesDropped += 1 }
            return
        }
        guard let retimed = Self.retimed(sampleBuffer, to: movieTime) else { return }
        if videoInput.append(retimed) {
            lastVideoPresentationTime = movieTime
            let seconds = movieTime.seconds
            stats.withLock {
                $0.framesWritten += 1
                $0.lastFrameTime = seconds
            }
        } else {
            logger.error("Video append failed: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)")
        }
    }

    /// Appends audio stamped on the host clock. Audio before the first frame, during pauses or after the end is
    /// dropped so every track stays aligned with the video.
    public func appendAudio(_ sampleBuffer: CMSampleBuffer, track: AudioTrackKind) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard writer.status == .writing, sessionStarted, let input = audioInputs[track] else { return }
        let hostTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let movieTime = timeline.movieTime(forHostTime: hostTime) else { return }
        guard input.isReadyForMoreMediaData else {
            stats.withLock { $0.audioSamplesDropped += 1 }
            return
        }
        guard let retimed = Self.retimed(sampleBuffer, to: movieTime) else { return }
        if !input.append(retimed) {
            logger.error("Audio append failed: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)")
        }
    }

    /// Ends the movie at `hostTime` (the last frame is held until then) and finishes the file. `completion` receives
    /// the movie's duration, on an arbitrary thread. The shared timeline must have been ended first.
    public func finish(at hostTime: CMTime, completion: @escaping @Sendable (Result<CMTime, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard sessionStarted, writer.status == .writing else {
            let error = writer.error.map { RecordingError.writerFailed($0.localizedDescription) } ?? RecordingError.noFramesCaptured
            writer.cancelWriting()
            completion(.failure(error))
            return
        }
        let duration = CMTimeMaximum(timeline.recordedDuration(at: hostTime), lastVideoPresentationTime ?? .zero)
        videoInput.markAsFinished()
        for input in audioInputs.values { input.markAsFinished() }
        writer.endSession(atSourceTime: duration)
        let box = WriterBox(writer: writer)
        writer.finishWriting {
            if box.writer.status == .completed {
                completion(.success(duration))
            } else {
                completion(.failure(RecordingError.writerFailed(box.writer.error?.localizedDescription ?? "finish")))
            }
        }
    }

    /// Stops writing and deletes the partial file.
    public func cancel() {
        dispatchPrecondition(condition: .onQueue(queue))
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    static func retimed(_ sampleBuffer: CMSampleBuffer, to presentationTime: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(1, count))
        if count > 0 {
            CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        }
        let offset = presentationTime - CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        for index in timing.indices {
            if timing[index].presentationTimeStamp.isValid { timing[index].presentationTimeStamp = timing[index].presentationTimeStamp + offset }
            if timing[index].decodeTimeStamp.isValid { timing[index].decodeTimeStamp = timing[index].decodeTimeStamp + offset }
        }
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer, sampleTimingEntryCount: timing.count, sampleTimingArray: &timing,
            sampleBufferOut: &copy)
        return status == noErr ? copy : nil
    }
}

/// Carries a writer into its own completion handler.
private struct WriterBox: @unchecked Sendable {
    let writer: AVAssetWriter
}

/// Checks which encoders this Mac runs in hardware.
public enum EncoderSupport {
    /// True when the codec has a hardware encoder; recording falls back to H.264 otherwise.
    public static func hasHardwareEncoder(for codec: VideoCodec) -> Bool {
        let codecType: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var properties: CFDictionary?
        var encoderID: CFString?
        let status = VTCopySupportedPropertyDictionaryForEncoder(
            width: 1920, height: 1080, codecType: codecType, encoderSpecification: specification, encoderIDOut: &encoderID,
            supportedPropertiesOut: &properties)
        return status == noErr
    }

    /// The codec to record with: the requested one when it has a hardware encoder, otherwise H.264.
    public static func effectiveCodec(for requested: VideoCodec) -> VideoCodec {
        requested == .hevc && !hasHardwareEncoder(for: .hevc) ? .h264 : requested
    }

    /// The frame rate to record at: 60 fps needs a hardware encoder; software encoding is capped at 30 fps.
    public static func effectiveFrameRate(_ requested: RecordingFrameRate, codec: VideoCodec) -> Int {
        hasHardwareEncoder(for: codec) ? requested.rawValue : min(30, requested.rawValue)
    }
}
