import AVFoundation
import CoreMedia
import Foundation
import Testing

@testable import RecordingKit

private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }

@Suite("Recording timeline")
struct RecordingTimelineTests {
    @Test func startsAtTheFirstFrame() {
        var timeline = RecordingTimeline()
        #expect(timeline.movieTime(forHostTime: seconds(100)) == nil)
        timeline.start(at: seconds(100))
        #expect(timeline.movieTime(forHostTime: seconds(99)) == nil)
        #expect(timeline.movieTime(forHostTime: seconds(100)) == .zero)
        #expect(timeline.movieTime(forHostTime: seconds(102.5))?.seconds == 2.5)
    }

    @Test func pausesAreCutOut() {
        var timeline = RecordingTimeline()
        timeline.start(at: seconds(10))
        timeline.pause(at: seconds(12))
        #expect(timeline.movieTime(forHostTime: seconds(13)) == nil)
        timeline.resume(at: seconds(15))
        // Three paused seconds are removed, so host 16 s is movie 3 s.
        #expect(timeline.movieTime(forHostTime: seconds(16))?.seconds == 3)
        #expect(timeline.recordedDuration(at: seconds(16)).seconds == 3)
        timeline.pause(at: seconds(17))
        #expect(timeline.recordedDuration(at: seconds(30)).seconds == 4)
        timeline.end(at: seconds(30))
        #expect(timeline.recordedDuration(at: seconds(40)).seconds == 4)
        #expect(timeline.movieTime(forHostTime: seconds(31)) == nil)
    }

    @Test func aPauseBeforeTheFirstFrameDoesNotShiftTheMovie() {
        var timeline = RecordingTimeline()
        timeline.pause(at: seconds(5))
        timeline.resume(at: seconds(8))
        timeline.start(at: seconds(9))
        #expect(timeline.movieTime(forHostTime: seconds(10))?.seconds == 1)
    }
}

@Suite("Recording options")
struct RecordingOptionsTests {
    @Test func sizePresetsFitWithoutUpscalingAndStayEven() {
        #expect(VideoSizePreset.native.fit(CGSize(width: 3025, height: 1965)) == CGSize(width: 3024, height: 1964))
        #expect(VideoSizePreset.fhd1080.fit(CGSize(width: 3840, height: 2160)) == CGSize(width: 1920, height: 1080))
        #expect(VideoSizePreset.fhd1080.fit(CGSize(width: 800, height: 600)) == CGSize(width: 800, height: 600))
        // Portrait content uses the rotated box.
        #expect(VideoSizePreset.hd720.fit(CGSize(width: 1080, height: 1920)) == CGSize(width: 720, height: 1280))
        // Unusual aspect ratios keep their shape.
        let wide = VideoSizePreset.fhd1080.fit(CGSize(width: 5120, height: 1000))
        #expect(wide.width == 1920)
        #expect(Int(wide.height) % 2 == 0)
    }

    @Test func bitrateScalesWithPixelsAndCodec() {
        let h264 = videoBitrate(pixelSize: CGSize(width: 1920, height: 1080), frameRate: 60, codec: .h264, quality: .high)
        let hevc = videoBitrate(pixelSize: CGSize(width: 1920, height: 1080), frameRate: 60, codec: .hevc, quality: .high)
        let small = videoBitrate(pixelSize: CGSize(width: 640, height: 360), frameRate: 30, codec: .h264, quality: .standard)
        #expect(hevc < h264)
        #expect(small == 1_000_000)
        #expect(videoBitrate(pixelSize: CGSize(width: 7680, height: 4320), frameRate: 60, codec: .h264, quality: .maximum) == 120_000_000)
    }

    @Test func preferencesDecodeMissingKeysWithDefaults() throws {
        let decoded = try JSONDecoder().decode(RecordingPreferences.self, from: Data(#"{"frameRate":30,"cameraStyle":{"shape":"square"}}"#.utf8))
        #expect(decoded.frameRate == .fps30)
        #expect(decoded.cameraStyle.shape == .square)
        #expect(decoded.cameraStyle.size == .medium)
        #expect(decoded.countdownSeconds == 3)
        #expect(decoded.mode == .instant)
    }

    @Test func requestsRoundTripThroughJSON() throws {
        var request = RecordingPreferences().request(for: .area(displayID: 7, rect: CGRect(x: 10, y: 20, width: 300, height: 200)))
        request.recordsMicrophone = true
        request.maximumDuration = 12
        let decoded = try JSONDecoder().decode(RecordingRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded == request)
    }

    @Test func cameraCornerRadiusFollowsShape() {
        #expect(CameraStyle(shape: .circle).cornerRadius(side: 200) == 100)
        #expect(CameraStyle(shape: .square).cornerRadius(side: 200) == 0)
        #expect(CameraStyle(shape: .roundedRectangle, cornerFraction: 0.25).cornerRadius(side: 200) == 50)
        #expect(CameraStyle(shape: .roundedRectangle, cornerFraction: 0.9).cornerRadius(side: 200) == 100)
    }
}

/// Builds synthetic samples like the ones ScreenCaptureKit and the microphone deliver.
enum SyntheticMedia {
    static func videoSample(width: Int, height: Int, hostTime: CMTime, luma: UInt8) -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &pixelBuffer)
        let buffer = pixelBuffer!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
            let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(base, plane == 0 ? Int32(luma) : 128, bytes)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: hostTime, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample!
    }

    static func audioSample(frames: Int, channels: Int, hostTime: CMTime, amplitude: Float) -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &format)
        let length = frames * channels * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        var samples = [Float](repeating: 0, count: frames * channels)
        for index in samples.indices { samples[index] = amplitude * sinf(Float(index / channels) * 0.05) }
        samples.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: length)
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block!, formatDescription: format!, sampleCount: frames, presentationTimeStamp: hostTime,
            packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }
}

@Suite(
    "Movie writing", .serialized,
    .disabled(if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
struct MovieWriterTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecordingKitTests-\(UUID().uuidString)")

    /// Writes two seconds of synthetic video with system and microphone audio, pausing for one second in the middle.
    private func writeSampleMovie(codec: VideoCodec = .h264) async throws -> (url: URL, duration: CMTime, kinds: [AudioTrackKind]) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "test.writer")
        let url = directory.appendingPathComponent("Capture.mov")
        let encoding = VideoEncoding(pixelSize: CGSize(width: 320, height: 240), codec: codec, frameRate: 30, bitrate: 1_000_000)
        let timeline = SharedTimeline()
        let writer = try MovieWriter(
            url: url, encoding: encoding, audio: [.system: ScreenSource.systemAudioFormat, .microphone: MicrophoneSource.format], queue: queue,
            timeline: timeline)
        let start = 1000.0
        queue.sync {
            for frame in 0..<90 {
                let time = start + Double(frame) / 30
                if frame == 30 { timeline.pause(at: seconds(time)) }
                if frame == 60 { timeline.resume(at: seconds(time)) }
                writer.appendVideo(SyntheticMedia.videoSample(width: 320, height: 240, hostTime: seconds(time), luma: UInt8(16 + frame)))
                // 1600 frames of audio per video frame at 48 kHz and 30 fps.
                let audioTime = CMTime(value: CMTimeValue((start * 48_000).rounded()) + CMTimeValue(frame * 1600), timescale: 48_000)
                writer.appendAudio(SyntheticMedia.audioSample(frames: 1600, channels: 2, hostTime: audioTime, amplitude: 0.3), track: .system)
                writer.appendAudio(SyntheticMedia.audioSample(frames: 1600, channels: 1, hostTime: audioTime, amplitude: 0.5), track: .microphone)
            }
        }
        let kinds = queue.sync { writer.audioTrackKinds }
        timeline.end(at: seconds(start + 3))
        let duration = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CMTime, Error>) in
            queue.async {
                writer.finish(at: seconds(start + 3)) { continuation.resume(with: $0) }
            }
        }
        // Frames inside the pause are skipped; the rest are written or, when the real-time encoder is busy, counted as dropped.
        let statistics = writer.statistics
        #expect(statistics.framesWritten + statistics.framesDropped == 60)
        #expect(statistics.framesWritten > 0)
        return (url, duration, kinds)
    }

    @Test func writesVideoAndAudioWithPausesRemoved() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (url, duration, kinds) = try await writeSampleMovie()
        #expect(kinds == [.system, .microphone])
        // Three seconds of host time minus the one-second pause.
        #expect(abs(duration.seconds - 2) < 0.05)
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(video.count == 1)
        #expect(audio.count == 2)
        let size = try await video[0].load(.naturalSize)
        #expect(size == CGSize(width: 320, height: 240))
    }

    @Test func finalizingMixesAudioIntoOneTrackWithoutReencodingVideo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (url, _, kinds) = try await writeSampleMovie()
        let output = directory.appendingPathComponent("Recording.mp4")
        let progress = ProgressBox()
        try await MovieFinalizer.finalize(source: url, destination: output, audioTrackKinds: kinds) { progress.record($0) }
        let asset = AVURLAsset(url: output)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(video.count == 1)
        #expect(audio.count == 1)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 2) < 0.1)
        let formats = try await video[0].load(.formatDescriptions)
        #expect(formats.first.map { CMFormatDescriptionGetMediaSubType($0) } == kCMVideoCodecType_H264)
        #expect(progress.last == 1)
        let poster = await MovieFinalizer.posterFrame(of: output)
        #expect(poster?.width == 320)
    }

    @Test func trimmingProducesTheRequestedLength() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (url, _, kinds) = try await writeSampleMovie()
        let output = directory.appendingPathComponent("Trimmed.mp4")
        try await MovieFinalizer.finalize(
            source: url, destination: output, audioTrackKinds: kinds, timeRange: CMTimeRange(start: seconds(0.5), duration: seconds(1)),
            exactTrim: true)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        #expect(abs(duration - 1) < 0.1)
    }

    @Test func finishingWithoutFramesFails() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = DispatchQueue(label: "test.empty")
        let writer = try MovieWriter(
            url: directory.appendingPathComponent("Empty.mov"),
            encoding: VideoEncoding(pixelSize: CGSize(width: 64, height: 64), codec: .h264, frameRate: 30, bitrate: 1_000_000), audio: [:],
            queue: queue, timeline: SharedTimeline())
        await #expect(throws: RecordingError.noFramesCaptured) {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CMTime, Error>) in
                queue.async { writer.finish(at: seconds(5)) { continuation.resume(with: $0) } }
            }
        }
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    func record(_ value: Double) {
        lock.withLock { values.append(value) }
    }

    var last: Double? { lock.withLock { values.last } }
}
