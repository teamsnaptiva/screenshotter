import AnnotationKit
import ExportKit
import Foundation
import Observation
import RecordingKit

/// Every user preference, as one Codable value. Missing keys decode to their defaults so that settings written by
/// older versions keep working when new preferences are added.
public struct SettingsSnapshot: Codable, Equatable, Sendable {
    // General
    public var hasCompletedOnboarding = false
    public var showDockIcon = false
    public var playSounds = true
    public var appearance: AppearanceMode = .system
    public var menuBarIcon: MenuBarIconStyle = .viewfinder

    // Capture
    public var captureCursor = false
    public var windowShadow = true
    /// Highlights the window under the pointer in area mode (clicking then captures that window). Off by default
    /// so area and window capture are clearly different; Space switches modes in the overlay.
    public var highlightWindowsInAreaMode = false
    public var showMagnifier = true
    public var showCrosshairGuides = false
    public var dimOpacity: Double = 0.4

    // After capture
    public var overlayEnterAction: OverlayEnterAction = .copy
    public var afterCaptureActions: [PostCaptureAction] = [.copy]
    public var showQuickAccess = true
    public var quickAccessPosition: QuickAccessPosition = .bottomRight
    /// Seconds before the quick-access thumbnail hides itself; 0 keeps it until dismissed.
    public var quickAccessAutoDismiss: Double = 6

    // Output
    public var saveFormat: ImageFormat = .png
    public var jpegQuality: Double = 0.9
    public var saveDirectoryPath: String = SettingsSnapshot.defaultSaveDirectory
    public var filenameTemplate: String = FilenameTemplate.defaultTemplate
    public var downscaleRetina = false
    public var saveCounter = 1

    // History
    public var historyEnabled = true
    public var historyLimit = 500
    public var historyMaxAgeDays = 0

    // Text recognition
    public var ocrLanguages: [String] = []

    // Annotations
    public var palette: [RGBAColor] = RGBAColor.defaultPalette
    public var toolStyles: [AnnotationTool: AnnotationStyle] = [:]
    public var toolbar: [ToolbarEntry] = AnnotationTool.defaultToolbar.map { ToolbarEntry(tool: $0) }
    public var toolbarSize: ToolbarSize = .regular
    public var lastTool: AnnotationTool = .arrow
    public var lastStamp = "👍"

    // Recording
    public var recording = RecordingPreferences()

    // State
    public var lastRegion: SavedRegion?

    public static var defaultSaveDirectory: String {
        (FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())).path
    }

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case hasCompletedOnboarding, showDockIcon, playSounds, appearance, menuBarIcon
        case captureCursor, windowShadow, highlightWindowsInAreaMode, showMagnifier, showCrosshairGuides, dimOpacity
        case overlayEnterAction, afterCaptureActions, showQuickAccess, quickAccessPosition, quickAccessAutoDismiss
        case saveFormat, jpegQuality, saveDirectoryPath, filenameTemplate, downscaleRetina, saveCounter
        case historyEnabled, historyLimit, historyMaxAgeDays
        case ocrLanguages
        case palette, toolStyles, toolbar, toolbarSize, lastTool, lastStamp
        case recording
        case lastRegion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SettingsSnapshot()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        hasCompletedOnboarding = value(.hasCompletedOnboarding, d.hasCompletedOnboarding)
        showDockIcon = value(.showDockIcon, d.showDockIcon)
        playSounds = value(.playSounds, d.playSounds)
        appearance = value(.appearance, d.appearance)
        menuBarIcon = value(.menuBarIcon, d.menuBarIcon)
        captureCursor = value(.captureCursor, d.captureCursor)
        windowShadow = value(.windowShadow, d.windowShadow)
        highlightWindowsInAreaMode = value(.highlightWindowsInAreaMode, d.highlightWindowsInAreaMode)
        showMagnifier = value(.showMagnifier, d.showMagnifier)
        showCrosshairGuides = value(.showCrosshairGuides, d.showCrosshairGuides)
        dimOpacity = value(.dimOpacity, d.dimOpacity)
        overlayEnterAction = value(.overlayEnterAction, d.overlayEnterAction)
        afterCaptureActions = value(.afterCaptureActions, d.afterCaptureActions)
        showQuickAccess = value(.showQuickAccess, d.showQuickAccess)
        quickAccessPosition = value(.quickAccessPosition, d.quickAccessPosition)
        quickAccessAutoDismiss = value(.quickAccessAutoDismiss, d.quickAccessAutoDismiss)
        saveFormat = value(.saveFormat, d.saveFormat)
        jpegQuality = value(.jpegQuality, d.jpegQuality)
        saveDirectoryPath = value(.saveDirectoryPath, d.saveDirectoryPath)
        filenameTemplate = value(.filenameTemplate, d.filenameTemplate)
        downscaleRetina = value(.downscaleRetina, d.downscaleRetina)
        saveCounter = value(.saveCounter, d.saveCounter)
        historyEnabled = value(.historyEnabled, d.historyEnabled)
        historyLimit = value(.historyLimit, d.historyLimit)
        historyMaxAgeDays = value(.historyMaxAgeDays, d.historyMaxAgeDays)
        ocrLanguages = value(.ocrLanguages, d.ocrLanguages)
        palette = value(.palette, d.palette)
        toolStyles = value(.toolStyles, d.toolStyles)
        toolbar = Self.normalizedToolbar(value(.toolbar, d.toolbar))
        toolbarSize = value(.toolbarSize, d.toolbarSize)
        lastTool = value(.lastTool, d.lastTool)
        lastStamp = value(.lastStamp, d.lastStamp)
        recording = value(.recording, d.recording)
        lastRegion = value(.lastRegion, d.lastRegion)
    }

    /// Ensures every tool appears exactly once (tools added in newer versions are appended as visible).
    public static func normalizedToolbar(_ entries: [ToolbarEntry]) -> [ToolbarEntry] {
        var seen = Set<AnnotationTool>()
        var result = entries.filter { seen.insert($0.tool).inserted }
        for tool in AnnotationTool.defaultToolbar where !seen.contains(tool) {
            result.append(ToolbarEntry(tool: tool))
        }
        return result
    }

    /// Style used for new annotations of `tool`.
    public func style(for tool: AnnotationTool) -> AnnotationStyle {
        toolStyles[tool] ?? tool.defaultStyle
    }

    public var saveDirectoryURL: URL { URL(fileURLWithPath: (saveDirectoryPath as NSString).expandingTildeInPath, isDirectory: true) }

    public var visibleTools: [AnnotationTool] { toolbar.filter(\.isVisible).map(\.tool) }
}

/// Observable, persistent application settings.
///
/// Reads and writes go through `values`; dynamic member lookup lets views write `settings.playSounds` and
/// `$settings.playSounds` directly.
@MainActor
@Observable
@dynamicMemberLookup
public final class AppSettings {
    public static let shared = AppSettings()

    public private(set) var values: SettingsSnapshot {
        didSet {
            guard values != oldValue else { return }
            persist()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "settings.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
        if let data = defaults.data(forKey: storageKey), let decoded = try? JSONDecoder().decode(SettingsSnapshot.self, from: data) {
            values = decoded
        } else {
            values = SettingsSnapshot()
        }
    }

    public subscript<T>(dynamicMember keyPath: WritableKeyPath<SettingsSnapshot, T>) -> T {
        get { values[keyPath: keyPath] }
        set { values[keyPath: keyPath] = newValue }
    }

    public func update(_ body: (inout SettingsSnapshot) -> Void) {
        var copy = values
        body(&copy)
        values = copy
    }

    /// Restores every preference to its default (onboarding state is kept).
    public func resetToDefaults() {
        let onboarding = values.hasCompletedOnboarding
        var fresh = SettingsSnapshot()
        fresh.hasCompletedOnboarding = onboarding
        values = fresh
    }

    /// JSON representation for "Export Settings…".
    public func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(values)
    }

    /// Replaces all settings with the contents of an exported JSON file.
    public func importJSON(_ data: Data) throws {
        values = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
    }

    /// Remembers a tool's style so new annotations reuse it.
    public func setStyle(_ style: AnnotationStyle, for tool: AnnotationTool) {
        values.toolStyles[tool] = style
    }

    /// Returns and increments the filename counter.
    public func nextSaveCounter() -> Int {
        let current = values.saveCounter
        values.saveCounter = current + 1
        return current
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(values)
            defaults.set(data, forKey: storageKey)
        } catch {
            Log.general.error("Failed to persist settings: \(error.localizedDescription, privacy: .public)")
        }
    }
}
