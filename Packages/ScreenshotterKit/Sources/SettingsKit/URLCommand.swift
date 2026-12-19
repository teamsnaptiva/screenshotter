import CoreGraphics
import Foundation
import RecordingKit

/// Capture modes offered by the menu bar, the all-in-one HUD and the URL scheme.
public enum CaptureMode: String, CaseIterable, Sendable, Identifiable {
    case area, window, fullscreen, scrolling, text, recording

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .fullscreen: "display"
        case .scrolling: "arrow.up.and.down.text.horizontal"
        case .text: "text.viewfinder"
        case .recording: "record.circle"
        }
    }
}

/// Commands accepted through the `screenshotter://` URL scheme (for Raycast, Alfred, Shortcuts, scripts).
///
/// ```
/// screenshotter://capture?mode=area|window|fullscreen|scrolling|text[&delay=3][&action=copy,save,editor,pin]
/// screenshotter://capture?rect=x,y,width,height[&action=…]     (global points, origin at the top-left of the main display)
/// screenshotter://capture?mode=scrolling&rect=x,y,width,height[&duration=10][&action=…]   (scripted scrolling capture)
/// screenshotter://repeat[?action=…]
/// screenshotter://all-in-one
/// screenshotter://open?path=/path/to/image.png
/// screenshotter://history
/// screenshotter://settings
/// screenshotter://record[?mode=area|window|fullscreen][&rect=x,y,width,height][&duration=30][&audio=system,mic][&mic=on|off]
///                       [&camera=on|off][&fps=30|60][&codec=h264|hevc][&size=native|2160|1440|1080|720][&studio=1]
/// screenshotter://record/stop
/// screenshotter://record/pause      (pauses, or resumes a paused recording)
/// screenshotter://record/cancel
/// ```
public enum URLCommand: Equatable, Sendable {
    case capture(mode: CaptureMode, delay: Int, actions: [PostCaptureAction]?, rect: CGRect?)
    /// Scrolling capture of a fixed area that finishes automatically after `duration` seconds.
    case scrollingCapture(rect: CGRect, duration: Int, actions: [PostCaptureAction]?)
    case repeatLast(actions: [PostCaptureAction]?)
    case allInOne
    case open(URL)
    case history
    case settings
    case record(RecordCommand)
    case stopRecording
    case togglePauseRecording
    case cancelRecording

    public static let scheme = "screenshotter"

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            query[item.name.lowercased()] = item.value ?? ""
        }
        let command = (url.host ?? components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? "").lowercased()
        let actions = query["action"].flatMap(Self.parseActions)

        switch command {
        case "capture":
            let mode = query["mode"].flatMap { CaptureMode(rawValue: $0.lowercased()) } ?? .area
            let delay = min(60, max(0, Int(query["delay"] ?? "") ?? 0))
            let rect = query["rect"].flatMap(Self.parseRect)
            if query["rect"] != nil && rect == nil { return nil }
            if mode == .scrolling, let rect {
                let duration = min(120, max(1, Int(query["duration"] ?? "") ?? 10))
                self = .scrollingCapture(rect: rect, duration: duration, actions: actions)
            } else {
                self = .capture(mode: mode, delay: delay, actions: actions, rect: rect)
            }
        case "repeat":
            self = .repeatLast(actions: actions)
        case "all-in-one", "allinone":
            self = .allInOne
        case "open":
            guard let path = query["path"], !path.isEmpty else { return nil }
            self = .open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        case "history":
            self = .history
        case "settings", "preferences":
            self = .settings
        case "record":
            let action = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() ?? ""
            switch action {
            case "":
                guard let command = RecordCommand(query: query) else { return nil }
                self = .record(command)
            case "stop": self = .stopRecording
            case "pause", "resume": self = .togglePauseRecording
            case "cancel": self = .cancelRecording
            default: return nil
            }
        default:
            return nil
        }
    }

    static func parseActions(_ value: String) -> [PostCaptureAction]? {
        let names = value.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let actions = names.compactMap { name -> PostCaptureAction? in
            switch name {
            case "copy": .copy
            case "save": .save
            case "editor", "edit", "openeditor": .openEditor
            case "pin": .pin
            default: nil
            }
        }
        return actions.isEmpty ? nil : actions
    }

    static func parseRect(_ value: String) -> CGRect? {
        let numbers = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

/// What to record and how, from `screenshotter://record`. Options left out use the user's recording settings.
public struct RecordCommand: Equatable, Sendable {
    public enum Target: String, Sendable {
        case area, window, fullscreen
    }

    public var target: Target
    /// Area to record without asking (global points, origin at the top-left of the main display).
    public var rect: CGRect?
    /// Stops automatically after this many seconds.
    public var duration: Int?
    public var systemAudio: Bool?
    public var microphone: Bool?
    public var camera: Bool?
    public var frameRate: Int?
    public var codec: String?
    public var size: String?
    public var studio: Bool?

    public init(
        target: Target = .area, rect: CGRect? = nil, duration: Int? = nil, systemAudio: Bool? = nil, microphone: Bool? = nil, camera: Bool? = nil,
        frameRate: Int? = nil, codec: String? = nil, size: String? = nil, studio: Bool? = nil
    ) {
        self.target = target
        self.rect = rect
        self.duration = duration
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.camera = camera
        self.frameRate = frameRate
        self.codec = codec
        self.size = size
        self.studio = studio
    }

    init?(query: [String: String]) {
        target = query["mode"].flatMap { Target(rawValue: $0.lowercased()) } ?? .area
        if let raw = query["rect"] {
            guard let rect = URLCommand.parseRect(raw) else { return nil }
            self.rect = rect
        }
        duration = query["duration"].flatMap { Int($0) }.map { min(3600, max(1, $0)) }
        if let audio = query["audio"]?.lowercased() {
            let sources = Set(audio.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            systemAudio = sources.contains("system")
            microphone = sources.contains("mic") || sources.contains("microphone")
        }
        if let mic = query["mic"].flatMap(Self.flag) { microphone = mic }
        camera = query["camera"].flatMap(Self.flag)
        frameRate = query["fps"].flatMap { Int($0) }.flatMap { [30, 60].contains($0) ? $0 : nil }
        codec = query["codec"].map { $0.lowercased() }.flatMap { ["h264", "hevc"].contains($0) ? $0 : nil }
        size = query["size"].map { $0.lowercased() }.flatMap { ["native", "2160", "1440", "1080", "720"].contains($0) ? $0 : nil }
        studio = query["studio"].flatMap(Self.flag)
    }

    /// The user's preferences with this command's options applied.
    public func applied(to preferences: RecordingPreferences) -> RecordingPreferences {
        var result = preferences
        if let systemAudio { result.recordsSystemAudio = systemAudio }
        if let microphone { result.recordsMicrophone = microphone }
        if let camera { result.recordsCamera = camera }
        if let frameRate, let rate = RecordingFrameRate(rawValue: frameRate) { result.frameRate = rate }
        if let codec, let value = VideoCodec(rawValue: codec) { result.codec = value }
        if let size {
            switch size {
            case "2160": result.sizePreset = .uhd2160
            case "1440": result.sizePreset = .qhd1440
            case "1080": result.sizePreset = .fhd1080
            case "720": result.sizePreset = .hd720
            default: result.sizePreset = .native
            }
        }
        if let studio { result.mode = studio ? .studio : .instant }
        return result
    }

    static func flag(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "1", "on", "true", "yes": true
        case "0", "off", "false", "no": false
        default: nil
        }
    }
}
