@preconcurrency import AVFoundation
import Foundation

/// What a recording in progress writes next to its files, so it can be recovered after a crash or power loss.
struct RecordingSessionInfo: Codable, Equatable {
    static let fileName = "session.json"

    var request: RecordingRequest
    var audioTrackKinds: [AudioTrackKind]
    var pixelWidth: Int
    var pixelHeight: Int
    var pointsPerPixel: Double
    var frameRate: Int
    var codec: VideoCodec
    var isWindow: Bool
    var createdAt: Date
    var sourceApplication: String?

    func write(to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func read(from directory: URL) throws -> RecordingSessionInfo {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RecordingSessionInfo.self, from: Data(contentsOf: directory.appendingPathComponent(fileName)))
    }
}

/// Finishes recordings that were interrupted (the app quit unexpectedly or the Mac lost power).
///
/// Movies are written in two-second fragments, so everything up to the last fragment is still playable.
public enum RecordingRecovery {
    /// Unfinished recording folders inside `directory` (the recordings working folder).
    public static func leftovers(in directory: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(RecordingSessionInfo.fileName).path) }
    }

    /// Turns an interrupted recording into a finished one (a movie, or a studio project).
    public static func recover(_ directory: URL) async throws -> RecordingResult {
        let info = try RecordingSessionInfo.read(from: directory)
        if info.request.mode == .studio {
            return try await recoverStudio(directory, info: info)
        }
        let raw = directory.appendingPathComponent("Capture.mov")
        let duration = try await playableDuration(of: raw)
        let destination = directory.appendingPathComponent("Recording.mp4")
        try await MovieFinalizer.finalize(source: raw, destination: destination, audioTrackKinds: info.audioTrackKinds)
        try? FileManager.default.removeItem(at: raw)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(RecordingSessionInfo.fileName))
        return result(url: destination, info: info, duration: duration, mode: .instant)
    }

    private static func recoverStudio(_ directory: URL, info: RecordingSessionInfo) async throws -> RecordingResult {
        let screen = directory.appendingPathComponent("screen.mov")
        let duration = try await playableDuration(of: screen)
        let camera = directory.appendingPathComponent("camera.mov")
        var cameraSize: CGSize?
        if FileManager.default.fileExists(atPath: camera.path),
            let track = try? await AVURLAsset(url: camera).loadTracks(withMediaType: .video).first
        {
            cameraSize = try? await track.load(.naturalSize)
        }
        if cameraSize == nil { try? FileManager.default.removeItem(at: camera) }
        let events = (try? StudioProject.readEvents(from: StudioProject.eventsURL(in: directory))) ?? []
        let cursorsDirectory = directory.appendingPathComponent("cursors", isDirectory: true)
        let cursorFiles = (try? FileManager.default.contentsOfDirectory(at: cursorsDirectory, includingPropertiesForKeys: nil)) ?? []
        let cursors: [CursorSprite] = cursorFiles.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CursorSprite.self, from: $0) }
        }
        .sorted { $0.id < $1.id }
        let manifest = StudioManifest(
            createdAt: info.createdAt, duration: duration, screenWidth: info.pixelWidth, screenHeight: info.pixelHeight,
            pointsPerPixel: info.pointsPerPixel, frameRate: info.frameRate, hasCamera: cameraSize != nil,
            cameraWidth: cameraSize.map { Int($0.width) }, cameraHeight: cameraSize.map { Int($0.height) }, audioTracks: info.audioTrackKinds,
            cursors: cursors, isWindow: info.isWindow, sourceApplication: info.sourceApplication)
        var recovered = manifest
        recovered.hasAlpha = info.isWindow
        recovered.hasDesktopBackground = FileManager.default.fileExists(atPath: directory.appendingPathComponent("desktop.jpg").path)
        try StudioProject.writeManifest(recovered, to: directory)
        var edit = StudioEdit()
        edit.camera.style = info.request.cameraStyle
        edit.camera.corner = info.request.cameraCorner ?? .bottomRight
        edit.cursor.isVisible = info.request.showsCursor
        edit.showsKeystrokes = info.request.effects.showKeystrokes
        edit.zoomSegments = ZoomPlanner.plan(events: events, duration: duration)
        try StudioProject(url: directory, manifest: recovered, edit: edit, events: events).saveEdit()
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(RecordingSessionInfo.fileName))
        return result(url: directory, info: info, duration: duration, mode: .studio)
    }

    private static func playableDuration(of url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecordingError.noFramesCaptured }
        let duration = try await track.load(.timeRange).duration.seconds
        guard duration > 0.1 else { throw RecordingError.noFramesCaptured }
        return duration
    }

    private static func result(url: URL, info: RecordingSessionInfo, duration: Double, mode: RecordingMode) -> RecordingResult {
        RecordingResult(
            fileURL: url, mode: mode, duration: duration, pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight, codec: info.codec,
            frameRate: info.frameRate, hasAudio: !info.audioTrackKinds.isEmpty, fileSize: RecordingSession.size(of: url), droppedFrames: 0,
            createdAt: info.createdAt, sourceApplication: info.sourceApplication)
    }
}
