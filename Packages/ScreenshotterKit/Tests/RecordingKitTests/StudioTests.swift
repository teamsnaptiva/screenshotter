import AVFoundation
import AnnotationKit
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import RecordingKit

@Suite("Zoom and pointer")
struct ZoomAndPointerTests {
    @Test func clicksAndTypingBecomeMergedZoomSegments() {
        let events = [
            RecordingEvent(t: 2, kind: .click, x: 0.2, y: 0.2),
            RecordingEvent(t: 3, kind: .click, x: 0.25, y: 0.2),
            RecordingEvent(t: 12, kind: .key, label: "⌘S"),
        ]
        let segments = ZoomPlanner.plan(events: events, duration: 20)
        #expect(segments.count == 2)
        #expect(abs(segments[0].start - 1.3) < 0.001)
        #expect(abs(segments[0].end - 5.2) < 0.001)
        #expect(segments[1].start == 11.5)
        #expect(segments.allSatisfy { $0.scale == ZoomPlanner.defaultScale })
    }

    @Test func zoomEasesInAndOut() {
        let segment = ZoomSegment(start: 1, end: 5, scale: 2)
        #expect(ZoomPlanner.scale(at: 0.5, segments: [segment]).scale == 1)
        #expect(ZoomPlanner.scale(at: 1, segments: [segment]).scale == 1)
        #expect(ZoomPlanner.scale(at: 3, segments: [segment]).scale == 2)
        let easing = ZoomPlanner.scale(at: 1.2, segments: [segment]).scale
        #expect(easing > 1 && easing < 2)
    }

    @Test func viewportStaysInsideTheContent() {
        let corner = ZoomPlanner.viewport(scale: 2, focus: CGPoint(x: 0.95, y: 0.02))
        #expect(corner == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        let centre = ZoomPlanner.viewport(scale: 4, focus: CGPoint(x: 0.5, y: 0.5))
        #expect(centre == CGRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25))
    }

    @Test func smoothingIsDeterministicAndLandsOnClicks() {
        var events: [RecordingEvent] = []
        for index in 0..<60 {
            let t = Double(index) / 60
            events.append(RecordingEvent(t: t, kind: .pointer, x: index % 2 == 0 ? 0.3 : 0.32, y: 0.5))
        }
        events.append(RecordingEvent(t: 1.5, kind: .pointer, x: 0.8, y: 0.8))
        events.append(RecordingEvent(t: 1.5, kind: .click, x: 0.8, y: 0.8))
        let a = CursorTrack(events: events, duration: 3, smoothing: 0.8)
        let b = CursorTrack(events: events, duration: 3, smoothing: 0.8)
        #expect(a.smoothed == b.smoothed)
        // Jitter between 0.30 and 0.32 is smoothed away…
        let jitter = a.position(at: 0.9).x
        #expect(jitter > 0.302 && jitter < 0.318)
        // …but at the click the pointer is exactly where the click happened.
        let atClick = a.position(at: 1.5)
        #expect(abs(atClick.x - 0.8) < 0.001 && abs(atClick.y - 0.8) < 0.001)
        #expect(a.idleTime(at: 2.5) > 0.9)
    }

    @Test func extremeSmoothingStaysStable() {
        let events = [RecordingEvent(t: 0, kind: .pointer, x: 0, y: 0), RecordingEvent(t: 0.5, kind: .pointer, x: 1, y: 1)]
        for smoothing in [0.0, 0.5, 1.0] {
            let track = CursorTrack(events: events, duration: 2, smoothing: CGFloat(smoothing))
            #expect(track.smoothed.allSatisfy { $0.x >= -0.01 && $0.x <= 1.01 })
            #expect(abs(track.position(at: 2).x - 1) < 0.02)
        }
    }

    @Test func trimAndCutsProduceKeptRanges() {
        var edit = StudioEdit()
        edit.trimStart = 1
        edit.trimEnd = 9
        edit.cuts = [3...4, 8.5...12]
        #expect(edit.keptRanges(duration: 10) == [1...3, 4...8.5])
        #expect(edit.editedDuration(duration: 10) == 6.5)
    }

    @Test func editsDecodeWithDefaultsForMissingKeys() throws {
        let edit = try JSONDecoder().decode(StudioEdit.self, from: Data(#"{"trimStart":2,"camera":{"corner":"topLeft"}}"#.utf8))
        #expect(edit.trimStart == 2)
        #expect(edit.camera.corner == .topLeft)
        #expect(edit.camera.isVisible)
        #expect(edit.cursor.scale == CursorLayout().scale)
    }
}

/// Builds a small studio project on disk from synthetic media.
enum StudioFixture {
    static func make(in directory: URL, duration: Double = 2, withCamera: Bool = true) async throws -> StudioProject {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "fixture")
        let timeline = SharedTimeline()
        let screen = try MovieWriter(
            url: directory.appendingPathComponent("screen.mov"),
            encoding: VideoEncoding(pixelSize: CGSize(width: 640, height: 400), codec: .h264, frameRate: 30, bitrate: 2_000_000),
            audio: [.system: ScreenSource.systemAudioFormat], queue: queue, timeline: timeline)
        let camera =
            withCamera
            ? try MovieWriter(
                url: directory.appendingPathComponent("camera.mov"),
                encoding: VideoEncoding(pixelSize: CGSize(width: 320, height: 180), codec: .h264, frameRate: 30, bitrate: 1_000_000), audio: [:],
                queue: queue, timeline: timeline, drivesTimeline: false) : nil
        let start = 500.0
        let frames = Int(duration * 30)
        for frame in 0..<frames {
            let time = CMTime(seconds: start + Double(frame) / 30, preferredTimescale: 600)
            let audioTime = CMTime(value: CMTimeValue(start * 48_000) + CMTimeValue(frame * 1600), timescale: 48_000)
            // Paced like a real recording so the real-time encoder never drops frames.
            queue.sync {
                screen.appendVideo(SyntheticMedia.videoSample(width: 640, height: 400, hostTime: time, luma: UInt8(40 + frame % 150)))
                screen.appendAudio(SyntheticMedia.audioSample(frames: 1600, channels: 2, hostTime: audioTime, amplitude: 0.2), track: .system)
                camera?.appendVideo(SyntheticMedia.videoSample(width: 320, height: 180, hostTime: time, luma: 200))
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        let end = CMTime(seconds: start + duration, preferredTimescale: 600)
        timeline.end(at: end)
        for writer in [screen, camera].compactMap({ $0 }) {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CMTime, Error>) in
                queue.async { writer.finish(at: end) { continuation.resume(with: $0) } }
            }
        }
        let events: [RecordingEvent] = [
            RecordingEvent(t: 0, kind: .pointer, x: 0.2, y: 0.3),
            RecordingEvent(t: 0.6, kind: .pointer, x: 0.6, y: 0.5),
            RecordingEvent(t: 0.7, kind: .click, x: 0.6, y: 0.5, button: .left),
            RecordingEvent(t: 0.8, kind: .release, x: 0.6, y: 0.5, button: .left),
            RecordingEvent(t: 0.9, kind: .key, label: "⌘K"),
        ]
        let lines = try events.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n")
        try Data(lines.utf8).write(to: StudioProject.eventsURL(in: directory))
        let manifest = StudioManifest(
            createdAt: Date(), duration: duration, screenWidth: 640, screenHeight: 400, pointsPerPixel: 0.5, frameRate: 30, hasCamera: withCamera,
            cameraWidth: withCamera ? 320 : nil, cameraHeight: withCamera ? 180 : nil, audioTracks: [.system], cursors: [], isWindow: false,
            sourceApplication: "Tests")
        try StudioProject.writeManifest(manifest, to: directory)
        var edit = StudioEdit()
        edit.zoomSegments = ZoomPlanner.plan(events: events, duration: duration)
        let project = StudioProject(url: directory, manifest: manifest, edit: edit, events: events)
        try project.saveEdit()
        return try StudioProject.open(directory)
    }
}

@Suite("Studio export", .serialized)
struct StudioExportTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Studio-\(UUID().uuidString).screenshotterrec")

    @Test func reportsWhetherTheGPUIsUsed() {
        // Visible in CI logs: virtual machines without a usable GPU render studio frames on the CPU.
        print("Studio rendering uses the GPU: \(StudioRenderer.hasUsableGPU)")
    }

    @Test func layoutCentresTheScreenAndPlacesTheCamera() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try await StudioFixture.make(in: directory, duration: 1)
        let layout = StudioLayout(manifest: project.manifest, edit: project.edit, preset: .hd720)
        #expect(layout.canvasSize == CGSize(width: 1280, height: 720))
        #expect(abs(layout.screenRect.midX - 640) < 1)
        #expect(abs(layout.screenRect.midY - 360) < 1)
        let camera = try #require(layout.cameraRect)
        #expect(camera.maxX < 1280 && camera.maxY < 720 && camera.minX > 640)
        #expect(layout.cameraCornerRadius == camera.width / 2)
    }

    @Test func rendersAFrameWithZoomPointerAndCamera() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try await StudioFixture.make(in: directory, duration: 1)
        let renderer = StudioRenderer(project: project, preset: .native)
        let screen = CIImage(color: CIColor(red: 0.95, green: 0.95, blue: 0.95)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 400))
        let camera = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.9)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))
        let image = try #require(renderer.image(screen: screen, camera: camera, at: 0.75))
        #expect(CGFloat(image.width) == renderer.layout.canvasSize.width)
        try SnapshotHelper.assertSnapshot(image, named: "studio-frame")
    }

    @Test func exportsMP4WithCutsApplied() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try await StudioFixture.make(in: directory, duration: 2)
        project.edit.cuts = [0.5...1.0]
        let output = directory.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        try await MovieExporter.export(project: project, options: ExportOptions(format: .mp4(.h264), sizePreset: .hd720), to: output)
        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 1.5) < 0.1)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await video.load(.naturalSize) == CGSize(width: 1280, height: 720))
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func exportsTransparentProRes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try await StudioFixture.make(in: directory, duration: 1, withCamera: false)
        project.edit.frame.background = .transparent
        let output = directory.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await MovieExporter.export(project: project, options: ExportOptions(format: .proRes4444, sizePreset: .hd720), to: output)
        let video = try #require(try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first)
        let formats = try await video.load(.formatDescriptions)
        #expect(formats.first.map { CMFormatDescriptionGetMediaSubType($0) } == kCMVideoCodecType_AppleProRes4444)
    }

    @Test func exportsGIF() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try await StudioFixture.make(in: directory, duration: 1, withCamera: false)
        let output = directory.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: output) }
        try await MovieExporter.export(project: project, options: ExportOptions(format: .gif, gifFrameRate: 10, gifMaximumWidth: 400), to: output)
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) >= 2)
        let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(first.width == 400)
    }
}

/// Snapshot comparison for rendered frames, following the annotation renderer's snapshot conventions.
enum SnapshotHelper {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("__Snapshots__")

    static func assertSnapshot(_ image: CGImage, named name: String, tolerance: Double = 0.02) throws {
        let url = directory.appendingPathComponent("\(name).png")
        let record = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1"
        if record || !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return
        }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let reference = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(reference.width == image.width && reference.height == image.height)
        let difference = meanDifference(reference, image)
        #expect(difference <= tolerance, "Snapshot \(name) differs by \(difference)")
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    static func meanDifference(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 1 }
        let pa = pixels(a)
        let pb = pixels(b)
        var total = 0
        for index in pa.indices { total += abs(Int(pa[index]) - Int(pb[index])) }
        return Double(total) / Double(pa.count * 255)
    }
}
