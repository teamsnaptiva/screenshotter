import CoreGraphics
import Foundation

/// How a recording is captured.
public enum RecordingMode: String, Codable, CaseIterable, Sendable {
    /// What is on screen is recorded, including the camera bubble and effects; the file is ready on Stop.
    case instant
    /// Screen, camera, audio and pointer events are kept as separate tracks and combined in the editor.
    case studio
}

/// Video codec of a recording or export.
public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    /// H.264: plays everywhere.
    case h264
    /// HEVC: about a third smaller at the same quality.
    case hevc
}

/// Frames per second captured from the screen.
public enum RecordingFrameRate: Int, Codable, CaseIterable, Sendable {
    case fps30 = 30
    case fps60 = 60
}

/// Bitrate level for encoded video.
public enum RecordingQuality: String, Codable, CaseIterable, Sendable {
    case standard
    case high
    case maximum

    /// Bits spent per pixel per frame with H.264. Screen content compresses well, so these stay modest.
    var bitsPerPixel: Double {
        switch self {
        case .standard: 0.05
        case .high: 0.09
        case .maximum: 0.16
        }
    }
}

/// The largest output frame a recording or export may use. Frames are never upscaled.
public enum VideoSizePreset: String, Codable, CaseIterable, Sendable {
    case native
    case uhd2160
    case qhd1440
    case fhd1080
    case hd720

    /// The bounding box for landscape frames (portrait frames use it rotated), or nil for native size.
    public var boundingBox: CGSize? {
        switch self {
        case .native: nil
        case .uhd2160: CGSize(width: 3840, height: 2160)
        case .qhd1440: CGSize(width: 2560, height: 1440)
        case .fhd1080: CGSize(width: 1920, height: 1080)
        case .hd720: CGSize(width: 1280, height: 720)
        }
    }

    /// Fits `pixelSize` into the preset's box keeping its aspect ratio, rounded down to even dimensions as video
    /// encoders require. Recordings are never upscaled; studio exports may be, so "1080p" means 1080p.
    public func fit(_ pixelSize: CGSize, upscale: Bool = false) -> CGSize {
        var target = pixelSize
        if let box = boundingBox {
            let oriented = pixelSize.width >= pixelSize.height ? box : CGSize(width: box.height, height: box.width)
            let fitted = min(oriented.width / max(1, pixelSize.width), oriented.height / max(1, pixelSize.height))
            let factor = upscale ? fitted : min(1, fitted)
            target = CGSize(width: pixelSize.width * factor, height: pixelSize.height * factor)
        }
        return CGSize(width: max(2, Self.even(target.width)), height: max(2, Self.even(target.height)))
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        CGFloat(Int(value.rounded()) & ~1)
    }
}

/// Encoder bitrate for a frame size, frame rate, codec and quality level, in bits per second.
public func videoBitrate(pixelSize: CGSize, frameRate: Int, codec: VideoCodec, quality: RecordingQuality) -> Int {
    let pixelsPerSecond = Double(pixelSize.width * pixelSize.height) * Double(frameRate)
    let efficiency = codec == .hevc ? 0.65 : 1.0
    let bits = pixelsPerSecond * quality.bitsPerPixel * efficiency
    return Int(min(120_000_000, max(1_000_000, bits)))
}

/// What a recording captures.
public enum RecordingTarget: Codable, Equatable, Sendable {
    /// A whole display.
    case display(id: CGDirectDisplayID)
    /// Part of a display, in the display's local coordinates (points, top-left origin).
    case area(displayID: CGDirectDisplayID, rect: CGRect)
    /// One window, followed wherever it moves and whatever covers it.
    case window(id: CGWindowID)
}

/// Shape of the camera bubble.
public enum CameraShape: String, Codable, CaseIterable, Sendable {
    case circle
    case roundedRectangle
    case square
}

/// Size of the camera bubble, as a fraction of the shorter side of the recorded area.
public enum CameraSize: String, Codable, CaseIterable, Sendable {
    case small
    case medium
    case large

    public var fraction: CGFloat {
        switch self {
        case .small: 0.18
        case .medium: 0.26
        case .large: 0.36
        }
    }

    /// Side length in points of the on-screen bubble used by instant recordings.
    public var bubbleSide: CGFloat {
        switch self {
        case .small: 150
        case .medium: 220
        case .large: 300
        }
    }
}

/// Camera bubble appearance, shared by the live bubble and the studio compositor.
public struct CameraStyle: Codable, Equatable, Sendable {
    public var shape: CameraShape = .circle
    public var size: CameraSize = .medium
    /// Corner radius of the rounded rectangle, as a fraction of the side (0…0.5).
    public var cornerFraction: CGFloat = 0.22
    public var mirrored = true
    public var showsBorder = true
    public var showsShadow = true

    public init(
        shape: CameraShape = .circle, size: CameraSize = .medium, cornerFraction: CGFloat = 0.22, mirrored: Bool = true,
        showsBorder: Bool = true, showsShadow: Bool = true
    ) {
        self.shape = shape
        self.size = size
        self.cornerFraction = cornerFraction
        self.mirrored = mirrored
        self.showsBorder = showsBorder
        self.showsShadow = showsShadow
    }

    /// Corner radius for a bubble with side `side`.
    public func cornerRadius(side: CGFloat) -> CGFloat {
        switch shape {
        case .circle: side / 2
        case .roundedRectangle: side * min(0.5, max(0, cornerFraction))
        case .square: 0
        }
    }

    private enum CodingKeys: String, CodingKey { case shape, size, cornerFraction, mirrored, showsBorder, showsShadow }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CameraStyle()
        shape = (try? c.decodeIfPresent(CameraShape.self, forKey: .shape)) ?? d.shape
        size = (try? c.decodeIfPresent(CameraSize.self, forKey: .size)) ?? d.size
        cornerFraction = (try? c.decodeIfPresent(CGFloat.self, forKey: .cornerFraction)) ?? d.cornerFraction
        mirrored = (try? c.decodeIfPresent(Bool.self, forKey: .mirrored)) ?? d.mirrored
        showsBorder = (try? c.decodeIfPresent(Bool.self, forKey: .showsBorder)) ?? d.showsBorder
        showsShadow = (try? c.decodeIfPresent(Bool.self, forKey: .showsShadow)) ?? d.showsShadow
    }
}

/// Which keys keystroke badges show.
public enum KeystrokeFilter: String, Codable, CaseIterable, Sendable {
    /// Only combinations with ⌘, ⌃ or ⌥ (and special keys such as Return or arrows). Typed text is never shown.
    case shortcutsOnly
    /// Every key, including typed letters.
    case allKeys
}

/// Pointer and keyboard effects.
public struct PointerEffects: Codable, Equatable, Sendable {
    /// Draws a ripple where the mouse is clicked.
    public var clickRipples = false
    /// Draws a soft halo around the pointer.
    public var highlightPointer = false
    /// Shows pressed shortcuts as badges at the bottom of the recording.
    public var showKeystrokes = false
    public var keystrokeFilter: KeystrokeFilter = .shortcutsOnly

    public init(clickRipples: Bool = false, highlightPointer: Bool = false, showKeystrokes: Bool = false, keystrokeFilter: KeystrokeFilter = .shortcutsOnly) {
        self.clickRipples = clickRipples
        self.highlightPointer = highlightPointer
        self.showKeystrokes = showKeystrokes
        self.keystrokeFilter = keystrokeFilter
    }

    private enum CodingKeys: String, CodingKey { case clickRipples, highlightPointer, showKeystrokes, keystrokeFilter }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PointerEffects()
        clickRipples = (try? c.decodeIfPresent(Bool.self, forKey: .clickRipples)) ?? d.clickRipples
        highlightPointer = (try? c.decodeIfPresent(Bool.self, forKey: .highlightPointer)) ?? d.highlightPointer
        showKeystrokes = (try? c.decodeIfPresent(Bool.self, forKey: .showKeystrokes)) ?? d.showKeystrokes
        keystrokeFilter = (try? c.decodeIfPresent(KeystrokeFilter.self, forKey: .keystrokeFilter)) ?? d.keystrokeFilter
    }
}

/// Everything a recording needs to start. One request type drives the menu, shortcuts, the URL scheme and, later,
/// the command-line tool and the MCP server.
public struct RecordingRequest: Codable, Equatable, Sendable {
    public var target: RecordingTarget
    public var mode: RecordingMode
    public var frameRate: RecordingFrameRate
    public var quality: RecordingQuality
    public var codec: VideoCodec
    public var sizePreset: VideoSizePreset
    public var showsCursor: Bool
    public var recordsSystemAudio: Bool
    public var recordsMicrophone: Bool
    /// Unique ID of the microphone (`AVCaptureDevice.uniqueID`); nil uses the system default input.
    public var microphoneID: String?
    public var recordsCamera: Bool
    /// Unique ID of the camera (`AVCaptureDevice.uniqueID`); nil uses the default camera.
    public var cameraID: String?
    public var cameraStyle: CameraStyle
    /// Corner of the camera bubble in studio recordings; nil uses the bottom right.
    public var cameraCorner: CameraCorner?
    public var effects: PointerEffects
    /// Hides Finder's desktop icons from the recording.
    public var hidesDesktopIcons: Bool
    /// Stops automatically after this many seconds of recorded time; nil records until stopped.
    public var maximumDuration: TimeInterval?

    public init(
        target: RecordingTarget,
        mode: RecordingMode = .instant,
        frameRate: RecordingFrameRate = .fps60,
        quality: RecordingQuality = .high,
        codec: VideoCodec = .h264,
        sizePreset: VideoSizePreset = .native,
        showsCursor: Bool = true,
        recordsSystemAudio: Bool = false,
        recordsMicrophone: Bool = false,
        microphoneID: String? = nil,
        recordsCamera: Bool = false,
        cameraID: String? = nil,
        cameraStyle: CameraStyle = CameraStyle(),
        cameraCorner: CameraCorner? = nil,
        effects: PointerEffects = PointerEffects(),
        hidesDesktopIcons: Bool = false,
        maximumDuration: TimeInterval? = nil
    ) {
        self.target = target
        self.mode = mode
        self.frameRate = frameRate
        self.quality = quality
        self.codec = codec
        self.sizePreset = sizePreset
        self.showsCursor = showsCursor
        self.recordsSystemAudio = recordsSystemAudio
        self.recordsMicrophone = recordsMicrophone
        self.microphoneID = microphoneID
        self.recordsCamera = recordsCamera
        self.cameraID = cameraID
        self.cameraStyle = cameraStyle
        self.cameraCorner = cameraCorner
        self.effects = effects
        self.hidesDesktopIcons = hidesDesktopIcons
        self.maximumDuration = maximumDuration
    }
}

/// A finished recording.
public struct RecordingResult: Codable, Equatable, Sendable {
    /// The playable movie (instant mode) or the studio project package (studio mode).
    public var fileURL: URL
    public var mode: RecordingMode
    public var duration: TimeInterval
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var codec: VideoCodec
    public var frameRate: Int
    public var hasAudio: Bool
    public var fileSize: Int64
    /// Frames the encoder could not accept in time.
    public var droppedFrames: Int
    public var createdAt: Date
    /// Name of the app whose window was in front when recording started.
    public var sourceApplication: String?

    public init(
        fileURL: URL, mode: RecordingMode, duration: TimeInterval, pixelWidth: Int, pixelHeight: Int, codec: VideoCodec, frameRate: Int,
        hasAudio: Bool, fileSize: Int64, droppedFrames: Int, createdAt: Date, sourceApplication: String?
    ) {
        self.fileURL = fileURL
        self.mode = mode
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.codec = codec
        self.frameRate = frameRate
        self.hasAudio = hasAudio
        self.fileSize = fileSize
        self.droppedFrames = droppedFrames
        self.createdAt = createdAt
        self.sourceApplication = sourceApplication
    }
}

/// Recording preferences kept in Settings ▸ Recording.
public struct RecordingPreferences: Codable, Equatable, Sendable {
    public var mode: RecordingMode = .instant
    public var frameRate: RecordingFrameRate = .fps60
    public var quality: RecordingQuality = .high
    public var codec: VideoCodec = .h264
    public var sizePreset: VideoSizePreset = .native
    public var showsCursor = true
    public var recordsSystemAudio = false
    public var recordsMicrophone = false
    public var microphoneID: String?
    public var recordsCamera = false
    public var cameraID: String?
    public var cameraStyle = CameraStyle()
    /// Where the camera bubble was last placed.
    public var cameraCorner: CameraCorner = .bottomRight
    public var effects = PointerEffects()
    public var hidesDesktopIcons = false
    /// Seconds of countdown before recording starts (0 starts at once).
    public var countdownSeconds = 3
    /// Copies the finished movie file to the clipboard.
    public var copyToClipboard = false
    /// Name of saved recordings; uses the same tokens as screenshot names.
    public var filenameTemplate = RecordingPreferences.defaultFilenameTemplate

    public static let defaultFilenameTemplate = "Screen Recording {date} at {time}"

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, frameRate, quality, codec, sizePreset, showsCursor, recordsSystemAudio, recordsMicrophone, microphoneID
        case recordsCamera, cameraID, cameraStyle, cameraCorner, effects, hidesDesktopIcons, countdownSeconds, copyToClipboard, filenameTemplate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RecordingPreferences()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        mode = value(.mode, d.mode)
        frameRate = value(.frameRate, d.frameRate)
        quality = value(.quality, d.quality)
        codec = value(.codec, d.codec)
        sizePreset = value(.sizePreset, d.sizePreset)
        showsCursor = value(.showsCursor, d.showsCursor)
        recordsSystemAudio = value(.recordsSystemAudio, d.recordsSystemAudio)
        recordsMicrophone = value(.recordsMicrophone, d.recordsMicrophone)
        microphoneID = (try? c.decodeIfPresent(String.self, forKey: .microphoneID)) ?? nil
        recordsCamera = value(.recordsCamera, d.recordsCamera)
        cameraID = (try? c.decodeIfPresent(String.self, forKey: .cameraID)) ?? nil
        cameraStyle = value(.cameraStyle, d.cameraStyle)
        cameraCorner = value(.cameraCorner, d.cameraCorner)
        effects = value(.effects, d.effects)
        hidesDesktopIcons = value(.hidesDesktopIcons, d.hidesDesktopIcons)
        countdownSeconds = value(.countdownSeconds, d.countdownSeconds)
        copyToClipboard = value(.copyToClipboard, d.copyToClipboard)
        filenameTemplate = value(.filenameTemplate, d.filenameTemplate)
    }

    /// A request for `target` using these preferences.
    public func request(for target: RecordingTarget) -> RecordingRequest {
        RecordingRequest(
            target: target, mode: mode, frameRate: frameRate, quality: quality, codec: codec, sizePreset: sizePreset, showsCursor: showsCursor,
            recordsSystemAudio: recordsSystemAudio, recordsMicrophone: recordsMicrophone, microphoneID: microphoneID, recordsCamera: recordsCamera,
            cameraID: cameraID, cameraStyle: cameraStyle, cameraCorner: cameraCorner, effects: effects, hidesDesktopIcons: hidesDesktopIcons)
    }
}
