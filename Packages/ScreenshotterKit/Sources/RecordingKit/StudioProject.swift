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
    /// 2: Studio Pro edits (speed, captions, overlays, cards, chapters, camera layouts, new backgrounds). Older apps
    /// refuse version 2 projects instead of opening them and dropping what they do not know.
    public static let currentVersion = 2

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
    /// `screen.mov` keeps transparency (window recordings with their shadow and rounded corners).
    public var hasAlpha: Bool = false
    /// The desktop picture at the time of recording, saved as `desktop.jpg` in the package.
    public var hasDesktopBackground: Bool = false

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

    private enum CodingKeys: String, CodingKey {
        case version, createdAt, duration, screenWidth, screenHeight, pointsPerPixel, frameRate, hasCamera, cameraWidth, cameraHeight
        case audioTracks, cursors, isWindow, sourceApplication, hasAlpha, hasDesktopBackground
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        duration = try c.decode(Double.self, forKey: .duration)
        screenWidth = try c.decode(Int.self, forKey: .screenWidth)
        screenHeight = try c.decode(Int.self, forKey: .screenHeight)
        pointsPerPixel = try c.decode(Double.self, forKey: .pointsPerPixel)
        frameRate = try c.decode(Int.self, forKey: .frameRate)
        hasCamera = try c.decode(Bool.self, forKey: .hasCamera)
        cameraWidth = try c.decodeIfPresent(Int.self, forKey: .cameraWidth)
        cameraHeight = try c.decodeIfPresent(Int.self, forKey: .cameraHeight)
        audioTracks = decodeOrDefault(c, .audioTracks, [])
        cursors = decodeOrDefault(c, .cursors, [])
        isWindow = decodeOrDefault(c, .isWindow, false)
        sourceApplication = try c.decodeIfPresent(String.self, forKey: .sourceApplication)
        hasAlpha = decodeOrDefault(c, .hasAlpha, false)
        hasDesktopBackground = decodeOrDefault(c, .hasDesktopBackground, false)
    }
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
    /// The pointer briefly squashes when clicking.
    public var clickAnimation = true
    public var rippleStyle: RippleStyle = .ring
    public var rippleColor: RGBAColor = .white

    public init(
        isVisible: Bool = true, scale: CGFloat = 1.4, smoothing: CGFloat = 0.6, hidesWhenIdle: Bool = true, clickRipples: Bool = true, highlight: Bool = false,
        clickAnimation: Bool = true, rippleStyle: RippleStyle = .ring, rippleColor: RGBAColor = .white
    ) {
        self.isVisible = isVisible
        self.scale = scale
        self.smoothing = smoothing
        self.hidesWhenIdle = hidesWhenIdle
        self.clickRipples = clickRipples
        self.highlight = highlight
        self.clickAnimation = clickAnimation
        self.rippleStyle = rippleStyle
        self.rippleColor = rippleColor
    }

    private enum CodingKeys: String, CodingKey {
        case isVisible, scale, smoothing, hidesWhenIdle, clickRipples, highlight, clickAnimation, rippleStyle, rippleColor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CursorLayout()
        isVisible = decodeOrDefault(c, .isVisible, d.isVisible)
        scale = decodeOrDefault(c, .scale, d.scale)
        smoothing = decodeOrDefault(c, .smoothing, d.smoothing)
        hidesWhenIdle = decodeOrDefault(c, .hidesWhenIdle, d.hidesWhenIdle)
        clickRipples = decodeOrDefault(c, .clickRipples, d.clickRipples)
        highlight = decodeOrDefault(c, .highlight, d.highlight)
        clickAnimation = decodeOrDefault(c, .clickAnimation, d.clickAnimation)
        rippleStyle = decodeOrDefault(c, .rippleStyle, d.rippleStyle)
        rippleColor = decodeOrDefault(c, .rippleColor, d.rippleColor)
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
        isEnabled: true, background: .wallpaper(Wallpaper.all[0].id), padding: 56, cornerRadius: 14, shadowRadius: 28, shadowOpacity: 0.35,
        aspect: .landscape16x9)
    /// An image in the project package used as the background instead of `frame.background`.
    public var backgroundImage: String?
    /// Blur radius (relative to a 1280-pixel recording) applied to `backgroundImage`.
    public var backgroundBlur: CGFloat = 0
    public var deviceFrame: DeviceFrame = .none
    /// Text in the browser frame's address field.
    public var browserAddress = "example.com"
    public var camera = CameraLayout()
    /// Camera arrangement changes over time; stretches without a segment use the bubble.
    public var cameraSegments: [CameraSegment] = []
    public var cursor = CursorLayout()
    public var motionBlur = true
    /// 0…1: how strong motion blur is during zooms and fast pointer moves.
    public var motionBlurAmount: CGFloat = 0.5
    public var showsKeystrokes = true
    public var speedSegments: [SpeedSegment] = []
    public var captions: [Caption] = []
    public var captionStyle = CaptionStyle()
    /// BCP 47 language of the captions (from recognition), used to label subtitle and chapter tracks.
    public var captionLanguage: String?
    public var overlays: [VideoOverlay] = []
    public var intro = TitleCard()
    public var outro = TitleCard()
    public var chapters: [Chapter] = []
    public var systemVolume: Float = 1
    public var microphoneVolume: Float = 1
    public var audio = AudioProcessing()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case trimStart, trimEnd, cuts, zoomSegments, frame, backgroundImage, backgroundBlur, deviceFrame, browserAddress, camera, cameraSegments
        case cursor, motionBlur, motionBlurAmount, showsKeystrokes, speedSegments, captions, captionStyle, captionLanguage, overlays, intro, outro, chapters
        case systemVolume, microphoneVolume, audio
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StudioEdit()
        trimStart = decodeOrDefault(c, .trimStart, d.trimStart)
        trimEnd = (try? c.decodeIfPresent(Double.self, forKey: .trimEnd)) ?? nil
        cuts = decodeOrDefault(c, .cuts, d.cuts)
        zoomSegments = decodeOrDefault(c, .zoomSegments, d.zoomSegments)
        frame = decodeOrDefault(c, .frame, d.frame)
        backgroundImage = (try? c.decodeIfPresent(String.self, forKey: .backgroundImage)) ?? nil
        backgroundBlur = decodeOrDefault(c, .backgroundBlur, d.backgroundBlur)
        deviceFrame = decodeOrDefault(c, .deviceFrame, d.deviceFrame)
        browserAddress = decodeOrDefault(c, .browserAddress, d.browserAddress)
        camera = decodeOrDefault(c, .camera, d.camera)
        cameraSegments = decodeOrDefault(c, .cameraSegments, d.cameraSegments)
        cursor = decodeOrDefault(c, .cursor, d.cursor)
        motionBlur = decodeOrDefault(c, .motionBlur, d.motionBlur)
        motionBlurAmount = decodeOrDefault(c, .motionBlurAmount, d.motionBlurAmount)
        showsKeystrokes = decodeOrDefault(c, .showsKeystrokes, d.showsKeystrokes)
        speedSegments = decodeOrDefault(c, .speedSegments, d.speedSegments)
        captions = decodeOrDefault(c, .captions, d.captions)
        captionStyle = decodeOrDefault(c, .captionStyle, d.captionStyle)
        captionLanguage = (try? c.decodeIfPresent(String.self, forKey: .captionLanguage)) ?? nil
        overlays = decodeOrDefault(c, .overlays, d.overlays)
        intro = decodeOrDefault(c, .intro, d.intro)
        outro = decodeOrDefault(c, .outro, d.outro)
        chapters = decodeOrDefault(c, .chapters, d.chapters)
        systemVolume = decodeOrDefault(c, .systemVolume, d.systemVolume)
        microphoneVolume = decodeOrDefault(c, .microphoneVolume, d.microphoneVolume)
        audio = decodeOrDefault(c, .audio, d.audio)
    }

    /// The edited movie's timeline: trims, cuts, speed changes and title cards.
    public func timeline(duration: Double) -> EditTimeline {
        EditTimeline(
            keptRanges: keptRanges(duration: duration), speedSegments: speedSegments, introDuration: intro.effectiveDuration,
            outroDuration: outro.effectiveDuration)
    }

    /// Camera arrangement at recording time `time`.
    public func cameraArrangement(at time: Double) -> CameraArrangement {
        cameraSegments.last { time >= $0.start && time < $0.end }?.arrangement ?? .bubble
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

    /// Length of the edited movie, including speed changes and title cards.
    public func editedDuration(duration: Double) -> Double {
        timeline(duration: duration).duration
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
    /// Images the user added (background, logo), referenced by file name from the edit.
    public func assetURL(_ name: String) -> URL { url.appendingPathComponent("assets", isDirectory: true).appendingPathComponent(name) }
    public var desktopBackgroundURL: URL { url.appendingPathComponent("desktop.jpg") }
    /// An overlay's annotations drawn at recording resolution on a transparent canvas.
    public func overlayImageURL(_ id: UUID) -> URL { assetURL("overlay-\(id.uuidString).png") }
    /// The microphone after voice enhancement, cached for preview and export.
    public var enhancedMicrophoneURL: URL { url.appendingPathComponent("mic-enhanced.m4a") }
    /// System audio after loudness levelling, cached for preview and export.
    public var normalizedSystemURL: URL { url.appendingPathComponent("system-levelled.m4a") }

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
    /// Saves the edit. A project from an older version is marked as current first, because the saved edit may use
    /// what older versions do not understand.
    public func saveEdit() throws {
        if manifest.version < StudioManifest.currentVersion {
            var upgraded = manifest
            upgraded.version = StudioManifest.currentVersion
            try Self.writeManifest(upgraded, to: url)
        }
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
