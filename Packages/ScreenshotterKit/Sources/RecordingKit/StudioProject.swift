import AnnotationKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// One pointer or keyboard event of a studio recording, on the movie timeline.
///
/// Positions are normalized to the recorded content (0…1, origin at the top-left), so they stay correct whatever size
/// the movie is exported at.
public struct RecordingEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Pointer position sample.
        case pointer
        /// Mouse button pressed.
        case click
        /// Mouse button released.
        case release
        /// A formatted key press.
        case key
        /// The pointer's appearance changed to the sprite `cursor`.
        case cursor
    }

    /// Seconds on the movie timeline.
    public var t: Double
    public var kind: Kind
    public var x: Double?
    public var y: Double?
    public var button: PointerClick.Button?
    public var label: String?
    public var cursor: String?

    public init(t: Double, kind: Kind, x: Double? = nil, y: Double? = nil, button: PointerClick.Button? = nil, label: String? = nil, cursor: String? = nil) {
        self.t = t
        self.kind = kind
        self.x = x
        self.y = y
        self.button = button
        self.label = label
        self.cursor = cursor
    }

    public var point: CGPoint? {
        guard let x, let y else { return nil }
        return CGPoint(x: x, y: y)
    }
}

/// A cursor image recorded during a studio recording.
public struct CursorSprite: Codable, Equatable, Sendable {
    public var id: String
    /// Size in points.
    public var width: Double
    public var height: Double
    /// Hot spot in points from the top-left.
    public var hotSpotX: Double
    public var hotSpotY: Double

    public init(id: String, width: Double, height: Double, hotSpotX: Double, hotSpotY: Double) {
        self.id = id
        self.width = width
        self.height = height
        self.hotSpotX = hotSpotX
        self.hotSpotY = hotSpotY
    }
}

/// Describes the files of a studio recording package.
public struct StudioManifest: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var createdAt: Date
    public var duration: Double
    /// Pixel size of `screen.mov`.
    public var screenWidth: Int
    public var screenHeight: Int
    /// Points of recorded content per pixel of `screen.mov` (for sizing cursor sprites).
    public var pointsPerPixel: Double
    public var frameRate: Int
    public var hasCamera: Bool
    public var cameraWidth: Int?
    public var cameraHeight: Int?
    /// Audio tracks inside `screen.mov`, in file order.
    public var audioTracks: [AudioTrackKind]
    public var cursors: [CursorSprite]
    /// Whether the recorded content was a single window (it may have a transparent margin when exported).
    public var isWindow: Bool
    public var sourceApplication: String?

    public init(
        createdAt: Date, duration: Double, screenWidth: Int, screenHeight: Int, pointsPerPixel: Double, frameRate: Int, hasCamera: Bool,
        cameraWidth: Int?, cameraHeight: Int?, audioTracks: [AudioTrackKind], cursors: [CursorSprite], isWindow: Bool, sourceApplication: String?
    ) {
        version = Self.currentVersion
        self.createdAt = createdAt
        self.duration = duration
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.pointsPerPixel = pointsPerPixel
        self.frameRate = frameRate
        self.hasCamera = hasCamera
        self.cameraWidth = cameraWidth
        self.cameraHeight = cameraHeight
        self.audioTracks = audioTracks
        self.cursors = cursors
        self.isWindow = isWindow
        self.sourceApplication = sourceApplication
    }

    public var screenSize: CGSize { CGSize(width: screenWidth, height: screenHeight) }
}

/// Where the camera bubble sits in the exported video.
public enum CameraCorner: String, Codable, CaseIterable, Sendable {
    case bottomRight, bottomLeft, topRight, topLeft
}

/// Camera layout of a studio export.
public struct CameraLayout: Codable, Equatable, Sendable {
    public var isVisible = true
    public var style = CameraStyle()
    public var corner: CameraCorner = .bottomRight
    /// Margin from the canvas edges, as a fraction of the shorter canvas side.
    public var margin: CGFloat = 0.035

    public init(isVisible: Bool = true, style: CameraStyle = CameraStyle(), corner: CameraCorner = .bottomRight, margin: CGFloat = 0.035) {
        self.isVisible = isVisible
        self.style = style
        self.corner = corner
        self.margin = margin
    }

    private enum CodingKeys: String, CodingKey { case isVisible, style, corner, margin }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CameraLayout()
        isVisible = (try? c.decodeIfPresent(Bool.self, forKey: .isVisible)) ?? d.isVisible
        style = (try? c.decodeIfPresent(CameraStyle.self, forKey: .style)) ?? d.style
        corner = (try? c.decodeIfPresent(CameraCorner.self, forKey: .corner)) ?? d.corner
        margin = (try? c.decodeIfPresent(CGFloat.self, forKey: .margin)) ?? d.margin
    }
}

/// Pointer rendering of a studio export.
public struct CursorLayout: Codable, Equatable, Sendable {
    public var isVisible = true
    /// Size multiplier for the pointer sprite.
    public var scale: CGFloat = 1.4
    /// 0 follows the raw movement; 1 glides very smoothly.
    public var smoothing: CGFloat = 0.6
    public var hidesWhenIdle = true
    public var clickRipples = true
    public var highlight = false

    public init(
        isVisible: Bool = true, scale: CGFloat = 1.4, smoothing: CGFloat = 0.6, hidesWhenIdle: Bool = true, clickRipples: Bool = true, highlight: Bool = false
    ) {
        self.isVisible = isVisible
        self.scale = scale
        self.smoothing = smoothing
        self.hidesWhenIdle = hidesWhenIdle
        self.clickRipples = clickRipples
        self.highlight = highlight
    }

    private enum CodingKeys: String, CodingKey { case isVisible, scale, smoothing, hidesWhenIdle, clickRipples, highlight }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CursorLayout()
        isVisible = (try? c.decodeIfPresent(Bool.self, forKey: .isVisible)) ?? d.isVisible
        scale = (try? c.decodeIfPresent(CGFloat.self, forKey: .scale)) ?? d.scale
        smoothing = (try? c.decodeIfPresent(CGFloat.self, forKey: .smoothing)) ?? d.smoothing
        hidesWhenIdle = (try? c.decodeIfPresent(Bool.self, forKey: .hidesWhenIdle)) ?? d.hidesWhenIdle
        clickRipples = (try? c.decodeIfPresent(Bool.self, forKey: .clickRipples)) ?? d.clickRipples
        highlight = (try? c.decodeIfPresent(Bool.self, forKey: .highlight)) ?? d.highlight
    }
}

/// A stretch of the timeline that is zoomed in.
public struct ZoomSegment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    /// Magnification (1 = no zoom).
    public var scale: CGFloat
    /// Fixed focus point (normalized); nil follows the pointer.
    public var focus: CGPoint?

    public init(id: UUID = UUID(), start: Double, end: Double, scale: CGFloat, focus: CGPoint? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.scale = scale
        self.focus = focus
    }

    public var duration: Double { end - start }
}

/// Everything the user changed in the recording editor. Missing keys decode to defaults.
public struct StudioEdit: Codable, Equatable, Sendable {
    /// Kept part of the recording, in seconds.
    public var trimStart: Double = 0
    public var trimEnd: Double?
    /// Removed stretches inside the kept part.
    public var cuts: [ClosedRange<Double>] = []
    public var zoomSegments: [ZoomSegment] = []
    public var frame = BeautifyStyle(
        isEnabled: true, background: BeautifyPreset.all[2].background, padding: 56, cornerRadius: 14, shadowRadius: 28, shadowOpacity: 0.35,
        aspect: .landscape16x9)
    public var camera = CameraLayout()
    public var cursor = CursorLayout()
    public var showsKeystrokes = true
    public var systemVolume: Float = 1
    public var microphoneVolume: Float = 1

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case trimStart, trimEnd, cuts, zoomSegments, frame, camera, cursor, showsKeystrokes, systemVolume, microphoneVolume
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StudioEdit()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        trimStart = value(.trimStart, d.trimStart)
        trimEnd = (try? c.decodeIfPresent(Double.self, forKey: .trimEnd)) ?? nil
        cuts = value(.cuts, d.cuts)
        zoomSegments = value(.zoomSegments, d.zoomSegments)
        frame = value(.frame, d.frame)
        camera = value(.camera, d.camera)
        cursor = value(.cursor, d.cursor)
        showsKeystrokes = value(.showsKeystrokes, d.showsKeystrokes)
        systemVolume = value(.systemVolume, d.systemVolume)
        microphoneVolume = value(.microphoneVolume, d.microphoneVolume)
    }

    /// The parts of the recording that play, in order, after trimming and cuts.
    public func keptRanges(duration: Double) -> [ClosedRange<Double>] {
        let end = min(duration, trimEnd ?? duration)
        let start = max(0, min(trimStart, end))
        guard end > start else { return [] }
        var ranges: [ClosedRange<Double>] = [start...end]
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            ranges = ranges.flatMap { range -> [ClosedRange<Double>] in
                guard cut.upperBound > range.lowerBound, cut.lowerBound < range.upperBound else { return [range] }
                var pieces: [ClosedRange<Double>] = []
                if cut.lowerBound > range.lowerBound { pieces.append(range.lowerBound...cut.lowerBound) }
                if cut.upperBound < range.upperBound { pieces.append(cut.upperBound...range.upperBound) }
                return pieces
            }
        }
        return ranges.filter { $0.upperBound - $0.lowerBound > 0.001 }
    }

    /// Length of the edited movie.
    public func editedDuration(duration: Double) -> Double {
        keptRanges(duration: duration).reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }
}

/// A studio recording package (`.screenshotterrec`): the recorded tracks, pointer events and the edit.
public struct StudioProject: Sendable {
    public static let fileExtension = "screenshotterrec"
    public static let utType = UTType(exportedAs: "dev.screenshotter.recording-project", conformingTo: .package)

    public let url: URL
    public var manifest: StudioManifest
    public var edit: StudioEdit
    public var events: [RecordingEvent]

    public var screenMovieURL: URL { url.appendingPathComponent("screen.mov") }
    public var cameraMovieURL: URL { url.appendingPathComponent("camera.mov") }
    public var cursorsDirectory: URL { url.appendingPathComponent("cursors", isDirectory: true) }

    public static func manifestURL(in url: URL) -> URL { url.appendingPathComponent("manifest.json") }
    public static func editURL(in url: URL) -> URL { url.appendingPathComponent("edit.json") }
    public static func eventsURL(in url: URL) -> URL { url.appendingPathComponent("events.jsonl") }

    public init(url: URL, manifest: StudioManifest, edit: StudioEdit, events: [RecordingEvent]) {
        self.url = url
        self.manifest = manifest
        self.edit = edit
        self.events = events
    }

    /// Opens a package. Projects from newer versions are refused rather than misread.
    public static func open(_ url: URL) throws -> StudioProject {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(StudioManifest.self, from: Data(contentsOf: manifestURL(in: url)))
        guard manifest.version <= StudioManifest.currentVersion else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSFilePathErrorKey: url.path])
        }
        let edit = (try? decoder.decode(StudioEdit.self, from: Data(contentsOf: editURL(in: url)))) ?? StudioEdit()
        let events = (try? readEvents(from: eventsURL(in: url))) ?? []
        return StudioProject(url: url, manifest: manifest, edit: edit, events: events)
    }

    /// Writes the edit (the only part that changes after recording).
    public func saveEdit() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(edit).write(to: Self.editURL(in: url), options: .atomic)
    }

    static func writeManifest(_ manifest: StudioManifest, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: manifestURL(in: url), options: .atomic)
    }

    static func readEvents(from url: URL) throws -> [RecordingEvent] {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        var events: [RecordingEvent] = []
        for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
            if let event = try? decoder.decode(RecordingEvent.self, from: Data(line)) { events.append(event) }
        }
        return events.sorted { $0.t < $1.t }
    }

    /// The image of a recorded cursor sprite.
    public func cursorImageURL(id: String) -> URL { cursorsDirectory.appendingPathComponent("\(id).png") }
}
