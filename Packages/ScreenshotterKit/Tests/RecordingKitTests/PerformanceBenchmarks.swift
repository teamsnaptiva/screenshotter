import AVFoundation
import Foundation
import Testing

@testable import RecordingKit

/// Measures the finishing and export budgets from docs/RECORDING.md on synthetic media.
/// Run with `RECORDING_BENCHMARKS=1 swift test --filter PerformanceBenchmarks`.
@Suite("Recording performance", .serialized, .enabled(if: ProcessInfo.processInfo.environment["RECORDING_BENCHMARKS"] != nil))
struct PerformanceBenchmarks {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Bench-\(UUID().uuidString)")

    /// Writes a movie as fast as the encoder allows (not paced like a live recording).
    private func writeMovie(to url: URL, seconds: Int, size: CGSize, fps: Int, audio: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let encoding = VideoEncoding(
            pixelSize: size, codec: .h264, frameRate: fps, bitrate: videoBitrate(pixelSize: size, frameRate: fps, codec: .h264, quality: .high))
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: encoding.outputSettings)
        writer.add(video)
        var audioInputs: [AVAssetWriterInput] = []
        if audio {
            for channels in [2, 1] {
                let input = AVAssetWriterInput(
                    mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels])
                writer.add(input)
                audioInputs.append(input)
            }
        }
        guard writer.startWriting() else { throw writer.error ?? RecordingError.writerFailed("Cannot start synthetic movie") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        // A blocked video input may need more audio before it becomes ready again.
        // Advance each track independently and finish it as soon as its last sample is written.
        var videoFrame = 0
        var audioFrames = Array(repeating: 0, count: audioInputs.count)
        let frameCount = seconds * fps
        var lastProgress = ContinuousClock.now
        while videoFrame < frameCount || audioFrames.contains(where: { $0 < frameCount }) {
            var advanced = false
            if videoFrame < frameCount && video.isReadyForMoreMediaData {
                let time = CMTime(value: CMTimeValue(videoFrame), timescale: CMTimeScale(fps))
                let sample = SyntheticMedia.videoSample(width: Int(size.width), height: Int(size.height), hostTime: time, luma: UInt8(20 + videoFrame % 200))
                guard video.append(sample) else { throw writer.error ?? RecordingError.writerFailed("Video sample rejected") }
                videoFrame += 1
                if videoFrame == frameCount { video.markAsFinished() }
                advanced = true
            }
            for (index, input) in audioInputs.enumerated() where audioFrames[index] < frameCount && input.isReadyForMoreMediaData {
                let time = CMTime(value: CMTimeValue(audioFrames[index] * 48_000 / fps), timescale: 48_000)
                let sample = SyntheticMedia.audioSample(frames: 48_000 * 2 / fps, channels: index == 0 ? 2 : 1, hostTime: time, amplitude: 0.2)
                guard input.append(sample) else { throw writer.error ?? RecordingError.writerFailed("Audio sample rejected") }
                audioFrames[index] += 2
                if audioFrames[index] >= frameCount { input.markAsFinished() }
                advanced = true
            }
            if advanced {
                lastProgress = .now
            } else {
                guard writer.status == .writing, ContinuousClock.now - lastProgress < .seconds(10) else {
                    throw writer.error ?? RecordingError.writerFailed("No progress writing synthetic media")
                }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    @Test func instantFinishIsFastForLongRecordings() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let raw = directory.appendingPathComponent("Capture.mov")
        try await writeMovie(to: raw, seconds: 300, size: CGSize(width: 1920, height: 1080), fps: 30, audio: true)
        let start = ContinuousClock.now
        try await MovieFinalizer.finalize(source: raw, destination: directory.appendingPathComponent("Recording.mp4"), audioTrackKinds: [.system, .microphone])
        let elapsed = (ContinuousClock.now - start).seconds
        print("BENCH finalize 5 min 1080p30 + 2 audio tracks: \(String(format: "%.2f", elapsed)) s")
        #expect(elapsed <= 3)

        // Validate the workload after timing it. Missing a track would make the benchmark faster.
        let asset = AVURLAsset(url: raw)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        for track in tracks {
            let duration = try await track.load(.timeRange).duration.seconds
            #expect(abs(duration - 300) < 0.1)
        }
    }

    @Test(arguments: [(2560, 1440, 60), (1920, 1080, 30)])
    func studioExportIsFasterThanRealTime(width: Int, height: Int, fps: Int) async throws {
        let project = directory.appendingPathExtension("screenshotterrec")
        defer { try? FileManager.default.removeItem(at: project) }
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try await writeMovie(
            to: project.appendingPathComponent("screen.mov"), seconds: 30, size: CGSize(width: width, height: height), fps: fps, audio: false)
        let manifest = StudioManifest(
            createdAt: Date(), duration: 30, screenWidth: width, screenHeight: height, pointsPerPixel: 0.5, frameRate: fps, hasCamera: false,
            cameraWidth: nil, cameraHeight: nil, audioTracks: [], cursors: [], isWindow: false, sourceApplication: nil)
        try StudioProject.writeManifest(manifest, to: project)
        let events: [RecordingEvent] = (0..<30).map { (second: Int) -> RecordingEvent in
            let kind: RecordingEvent.Kind = second % 5 == 0 ? .click : .pointer
            return RecordingEvent(t: Double(second), kind: kind, x: Double(second) / 30, y: 0.5)
        }
        var edit = StudioEdit()
        edit.zoomSegments = ZoomPlanner.plan(events: events, duration: 30)
        try StudioProject(url: project, manifest: manifest, edit: edit, events: events).saveEdit()
        let lines = try events.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n")
        try Data(lines.utf8).write(to: StudioProject.eventsURL(in: project))
        let output = directory.appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        // Reference: a plain transcode of the same movie, without the compositor.
        let plain = directory.appendingPathExtension("plain.mp4")
        defer { try? FileManager.default.removeItem(at: plain) }
        let plainStart = ContinuousClock.now
        try await MovieExporter.export(
            movie: project.appendingPathComponent("screen.mov"), options: ExportOptions(format: .mp4(.h264), sizePreset: .fhd1080), to: plain)
        print("BENCH plain transcode 30 s \(height)p\(fps) -> 1080p: \(String(format: "%.2f", (ContinuousClock.now - plainStart).seconds)) s")
        let start = ContinuousClock.now
        try await MovieExporter.export(project: try StudioProject.open(project), options: ExportOptions(format: .mp4(.h264), sizePreset: .fhd1080), to: output)
        let elapsed = (ContinuousClock.now - start).seconds
        print("BENCH studio export 30 s \(height)p\(fps) -> 1080p: \(String(format: "%.2f", elapsed)) s (\(String(format: "%.1f", 30 / elapsed))× real time)")
        // Exports are bound by the hardware decoder and encoder: at least twice as fast as playback on Apple silicon.
        #expect(30 / elapsed >= 2)
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
