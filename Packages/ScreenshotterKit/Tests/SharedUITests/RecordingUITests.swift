import AVFoundation
import AppKit
import Foundation
import ImageIO
import RecordingKit
import SettingsKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import SharedUI

/// Lays out the recording UI offscreen, checks it fits on a laptop screen and writes images to `UI_SNAPSHOT_DIR`
/// (when set) for visual review.
@MainActor
@Suite("Recording UI", .serialized)
struct RecordingUITests {
    private func settings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "RecordingUI-\(UUID())")!)
    }

    private func bar(_ model: RecordingControlModel, settings: AppSettings) -> NSHostingView<RecordingControlBar> {
        let actions = RecordingControlActions(
            start: {}, stop: {}, togglePause: {}, restart: {}, discard: {}, toggleMute: {}, toggleCameraVisibility: {}, preferencesChanged: {},
            showMicrophoneModes: {}, showVideoEffects: {})
        let host = NSHostingView(rootView: RecordingControlBar(model: model, settings: settings, actions: actions))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        return host
    }

    @Test func controlBarFitsAndShowsEveryPhase() throws {
        let settings = settings()
        settings.recording.recordsCamera = true
        settings.recording.recordsMicrophone = true
        let model = RecordingControlModel()
        model.targetDescription = "Area · 1280 × 720"
        model.microphones = [CaptureDeviceInfo(id: "mic", name: "MacBook Pro Microphone")]

        model.phase = .setup
        let setup = bar(model, settings: settings)
        // The setup bar must fit on a 13-inch display (1280 pt wide) with room to spare.
        #expect(setup.fittingSize.width < 1180)
        #expect(setup.fittingSize.height < 80)
        try writeSnapshot(setup, named: "recording-bar-setup")

        model.phase = .recording
        model.elapsed = 83
        model.hasMicrophone = true
        model.hasCamera = true
        model.microphoneLevel = 0.6
        let recording = bar(model, settings: settings)
        #expect(recording.fittingSize.width < 600)
        try writeSnapshot(recording, named: "recording-bar-recording")

        model.phase = .finishing(0.4)
        let finishing = bar(model, settings: settings)
        #expect(finishing.fittingSize.width < 500)
        try writeSnapshot(finishing, named: "recording-bar-finishing")
    }

    @Test func formatsElapsedTime() {
        #expect(RecordingControlBar.format(0) == "0:00")
        #expect(RecordingControlBar.format(83.9) == "1:23")
        #expect(RecordingControlBar.format(3725) == "1:02:05")
    }

    @Test func recordingPaneLaysOut() throws {
        let host = NSHostingView(rootView: RecordingPane(settings: settings()).frame(width: 560))
        host.frame = CGRect(origin: .zero, size: CGSize(width: 560, height: 1500))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try writeSnapshot(host, named: "settings-recording")
    }

    @Test(
        .disabled(
            if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
    func editorOpensAProjectAndBuildsItsPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EditorUI-\(UUID().uuidString).screenshotterrec")
        defer { try? FileManager.default.removeItem(at: directory) }
        try await RecordingFixture.make(in: directory)
        let controller = try RecordingEditorWindowController(projectURL: directory, settings: settings())
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        // The preview item appears once the composition is built.
        for _ in 0..<50 {
            if controller.modelForTesting.player.currentItem != nil, !controller.modelForTesting.thumbnails.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(controller.modelForTesting.player.currentItem != nil)
        #expect(controller.modelForTesting.errorMessage == nil)
        #expect(!controller.modelForTesting.edit.zoomSegments.isEmpty)

        // Editing saves into the project.
        controller.modelForTesting.edit.camera.corner = .topLeft
        controller.modelForTesting.flushSave()
        #expect(try StudioProject.open(directory).edit.camera.corner == .topLeft)
        if let content = window.contentView { try writeSnapshot(content, named: "recording-editor") }
        window.close()
    }

    // MARK: - Snapshots

    private var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["UI_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func writeSnapshot(_ view: NSView, named name: String) throws {
        guard let directory = outputDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = try #require(rep.cgImage)
        let url = directory.appendingPathComponent("\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// A small studio project written with the real writer, for UI tests.
enum RecordingFixture {
    static func make(in directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "ui.fixture")
        let timeline = SharedTimeline()
        let writer = try MovieWriter(
            url: directory.appendingPathComponent("screen.mov"),
            encoding: VideoEncoding(pixelSize: CGSize(width: 640, height: 400), codec: .h264, frameRate: 30, bitrate: 2_000_000), audio: [:],
            queue: queue, timeline: timeline)
        for frame in 0..<45 {
            let time = CMTime(seconds: 100 + Double(frame) / 30, preferredTimescale: 600)
            let sample = try frameSample(at: time, frame: frame)
            queue.sync { writer.appendVideo(sample) }
            try await Task.sleep(for: .milliseconds(4))
        }
        let end = CMTime(seconds: 101.5, preferredTimescale: 600)
        timeline.end(at: end)
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CMTime, Error>) in
            queue.async { writer.finish(at: end) { continuation.resume(with: $0) } }
        }
        let events = [
            RecordingEvent(t: 0.2, kind: .pointer, x: 0.3, y: 0.3),
            RecordingEvent(t: 0.6, kind: .click, x: 0.5, y: 0.5, button: .left),
        ]
        let lines = try events.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n")
        try Data(lines.utf8).write(to: StudioProject.eventsURL(in: directory))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let manifest = StudioManifest(
            createdAt: Date(), duration: 1.5, screenWidth: 640, screenHeight: 400, pointsPerPixel: 0.5, frameRate: 30, hasCamera: false,
            cameraWidth: nil, cameraHeight: nil, audioTracks: [], cursors: [], isWindow: false, sourceApplication: "Tests")
        try encoder.encode(manifest).write(to: StudioProject.manifestURL(in: directory))
        var edit = StudioEdit()
        edit.zoomSegments = ZoomPlanner.plan(events: events, duration: 1.5)
        try JSONEncoder().encode(edit).write(to: StudioProject.editURL(in: directory))
    }

    private static func frameSample(at time: CMTime, frame: Int) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault, 640, 400, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pixelBuffer)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), plane == 0 ? Int32(60 + frame * 2) : 128, bytes)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: try #require(format), sampleTiming: &timing,
            sampleBufferOut: &sample)
        return try #require(sample)
    }
}
