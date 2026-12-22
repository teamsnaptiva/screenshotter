import AnnotationKit
import CoreGraphics
import Foundation

/// Decodes a keyed value, falling back to a default when it is missing or unreadable (older projects).
func decodeOrDefault<K: CodingKey, T: Decodable>(_ c: KeyedDecodingContainer<K>, _ key: K, _ fallback: T) -> T {
    (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
}

/// How clicks are drawn in studio exports.
public enum RippleStyle: String, Codable, CaseIterable, Sendable {
    /// An expanding ring.
    case ring
    /// A filled circle that grows and fades.
    case pulse
    /// No ripple (the pointer still squashes when clicking).
    case none
}

/// A device or app frame drawn around the screen recording.
public enum DeviceFrame: String, Codable, CaseIterable, Sendable {
    case none
    /// A browser toolbar with window buttons and an address field.
    case browser
    /// A generic laptop: a dark bezel with a base below.
    case laptop
}

/// How the camera and the screen share the frame during a stretch of the recording.
public enum CameraArrangement: String, Codable, CaseIterable, Sendable {
    /// The camera bubble in its corner over the screen.
    case bubble
    /// The camera fills the frame; the screen is hidden.
    case fullscreen
    /// The screen on the left two thirds, the camera on the right third.
    case sideBySide
    /// Only the screen.
    case hidden
}

/// A stretch of the recording (recording seconds) with its own camera arrangement.
public struct CameraSegment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var arrangement: CameraArrangement

    public init(id: UUID = UUID(), start: Double, end: Double, arrangement: CameraArrangement) {
        self.id = id
        self.start = start
        self.end = end
        self.arrangement = arrangement
    }
}

/// A stretch of the recording (recording seconds) played faster or slower.
public struct SpeedSegment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    /// Playback rate: 2 plays twice as fast.
    public var rate: Double

    public static let allowedRates: [Double] = [0.5, 1.5, 2, 4, 8]

    public init(id: UUID = UUID(), start: Double, end: Double, rate: Double) {
        self.id = id
        self.start = start
        self.end = end
        self.rate = rate
    }
}

/// One recognized word with its timing (recording seconds), for word-by-word captions.
public struct CaptionWord: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// One caption shown between `start` and `end` (recording seconds).
public struct Caption: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var text: String
    /// Word timings from recognition; emptied when the text is edited by hand.
    public var words: [CaptionWord]

    public init(id: UUID = UUID(), start: Double, end: Double, text: String, words: [CaptionWord] = []) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

/// Look of burned-in captions.
public struct CaptionStyle: Codable, Equatable, Sendable {
    public enum Look: String, Codable, CaseIterable, Sendable {
        /// White text on a dark bar.
        case bar
        /// White text on a rounded dark pill.
        case pill
        /// Each word lights up as it is spoken.
        case karaoke
    }

    public enum Position: String, Codable, CaseIterable, Sendable {
        case bottom, top
    }

    public enum Size: String, Codable, CaseIterable, Sendable {
        case small, medium, large

        /// Text height as a fraction of the canvas height.
        public var fraction: CGFloat {
            switch self {
            case .small: 0.034
            case .medium: 0.044
            case .large: 0.058
            }
        }
    }

    public var isVisible = true
    public var look: Look = .pill
    public var position: Position = .bottom
    public var size: Size = .medium

    public init(isVisible: Bool = true, look: Look = .pill, position: Position = .bottom, size: Size = .medium) {
        self.isVisible = isVisible
        self.look = look
        self.position = position
        self.size = size
    }

    private enum CodingKeys: String, CodingKey { case isVisible, look, position, size }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionStyle()
        isVisible = decodeOrDefault(c, .isVisible, d.isVisible)
        look = decodeOrDefault(c, .look, d.look)
        position = decodeOrDefault(c, .position, d.position)
        size = decodeOrDefault(c, .size, d.size)
    }
}

/// Annotations drawn over the recording between `start` and `end` (recording seconds).
///
/// Annotation coordinates are in recording points (pixels × `pointsPerPixel`), so overlays stay attached to the
/// content when the view zooms.
public struct VideoOverlay: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var annotations: [Annotation]

    public init(id: UUID = UUID(), start: Double, end: Double, annotations: [Annotation]) {
        self.id = id
        self.start = start
        self.end = end
        self.annotations = annotations
    }
}

/// A title card shown before or after the recording.
public struct TitleCard: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var title = ""
    public var subtitle = ""
    /// Seconds on screen (1…5).
    public var duration: Double = 2.5
    /// Logo image file name inside the project package.
    public var logo: String?

    public init(isEnabled: Bool = false, title: String = "", subtitle: String = "", duration: Double = 2.5, logo: String? = nil) {
        self.isEnabled = isEnabled
        self.title = title
        self.subtitle = subtitle
        self.duration = duration
        self.logo = logo
    }

    /// Seconds the card adds to the movie.
    public var effectiveDuration: Double { isEnabled ? min(5, max(1, duration)) : 0 }

    private enum CodingKeys: String, CodingKey { case isEnabled, title, subtitle, duration, logo }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TitleCard()
        isEnabled = decodeOrDefault(c, .isEnabled, d.isEnabled)
        title = decodeOrDefault(c, .title, d.title)
        subtitle = decodeOrDefault(c, .subtitle, d.subtitle)
        duration = decodeOrDefault(c, .duration, d.duration)
        logo = (try? c.decodeIfPresent(String.self, forKey: .logo)) ?? nil
    }
}

/// A named moment in the recording (recording seconds).
public struct Chapter: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var time: Double
    public var title: String

    public init(id: UUID = UUID(), time: Double, title: String) {
        self.id = id
        self.time = time
        self.title = title
    }
}

/// Sound processing applied when playing and exporting.
public struct AudioProcessing: Codable, Equatable, Sendable {
    /// Cleans up and levels the microphone (high-pass, noise gate, compression, presence, loudness, limiter).
    public var enhanceVoice = true
    /// Integrated loudness target in LUFS.
    public var targetLoudness: Double = -16
    /// Levels system audio to the same target.
    public var normalizeSystemAudio = true

    public static let loudnessTargets: [Double] = [-14, -16, -19]

    public init(enhanceVoice: Bool = true, targetLoudness: Double = -16, normalizeSystemAudio: Bool = true) {
        self.enhanceVoice = enhanceVoice
        self.targetLoudness = targetLoudness
        self.normalizeSystemAudio = normalizeSystemAudio
    }

    private enum CodingKeys: String, CodingKey { case enhanceVoice, targetLoudness, normalizeSystemAudio }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AudioProcessing()
        enhanceVoice = decodeOrDefault(c, .enhanceVoice, d.enhanceVoice)
        targetLoudness = decodeOrDefault(c, .targetLoudness, d.targetLoudness)
        normalizeSystemAudio = decodeOrDefault(c, .normalizeSystemAudio, d.normalizeSystemAudio)
    }
}
