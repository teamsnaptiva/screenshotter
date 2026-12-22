import AnnotationKit
import Foundation
import os

/// A named look for studio recordings: background, frame, camera, pointer, captions, audio and title cards.
///
/// Images a style uses (a custom background, card logos) are stored with the style, so it can be applied to any
/// recording.
public struct StudioStyle: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var frame: BeautifyStyle
    /// "desktop.jpg" for the recording's own desktop picture, a file in the style library, or nil.
    public var backgroundImage: String?
    public var backgroundBlur: CGFloat
    public var deviceFrame: DeviceFrame
    public var browserAddress: String
    public var camera: CameraLayout
    public var cursor: CursorLayout
    public var motionBlur: Bool
    public var motionBlurAmount: CGFloat
    public var showsKeystrokes: Bool
    public var captionStyle: CaptionStyle
    public var audio: AudioProcessing
    public var intro: TitleCard
    public var outro: TitleCard

    /// The look of `edit`. Image file names are rewritten by the library when it stores the style.
    public init(id: UUID = UUID(), name: String, edit: StudioEdit) {
        self.id = id
        self.name = name
        frame = edit.frame
        backgroundImage = edit.backgroundImage
        backgroundBlur = edit.backgroundBlur
        deviceFrame = edit.deviceFrame
        browserAddress = edit.browserAddress
        camera = edit.camera
        cursor = edit.cursor
        motionBlur = edit.motionBlur
        motionBlurAmount = edit.motionBlurAmount
        showsKeystrokes = edit.showsKeystrokes
        captionStyle = edit.captionStyle
        audio = edit.audio
        intro = edit.intro
        outro = edit.outro
    }

    /// Applies the look to `edit`, keeping its content (timing, zooms, captions, overlays, chapters).
    /// Card titles are kept when the style's card has none.
    public func apply(to edit: inout StudioEdit) {
        edit.frame = frame
        edit.backgroundImage = backgroundImage
        edit.backgroundBlur = backgroundBlur
        edit.deviceFrame = deviceFrame
        edit.browserAddress = browserAddress
        edit.camera = camera
        edit.cursor = cursor
        edit.motionBlur = motionBlur
        edit.motionBlurAmount = motionBlurAmount
        edit.showsKeystrokes = showsKeystrokes
        edit.captionStyle = captionStyle
        edit.audio = audio
        edit.intro = merged(intro, keeping: edit.intro)
        edit.outro = merged(outro, keeping: edit.outro)
    }

    private func merged(_ card: TitleCard, keeping current: TitleCard) -> TitleCard {
        var result = card
        if result.title.isEmpty { result.title = current.title }
        if result.subtitle.isEmpty { result.subtitle = current.subtitle }
        return result
    }
}

/// Saved studio styles and the default one for new recordings, kept in Application Support.
public final class StudioStyleLibrary: Sendable {
    public static let shared = StudioStyleLibrary(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Screenshotter/Studio Styles", isDirectory: true))

    private struct Stored: Codable, Sendable {
        var styles: [StudioStyle] = []
        var defaultID: UUID?
    }

    public let directory: URL
    private let state: OSAllocatedUnfairLock<Stored>

    public init(directory: URL) {
        self.directory = directory
        let stored = (try? JSONDecoder().decode(Stored.self, from: Data(contentsOf: directory.appendingPathComponent("styles.json")))) ?? Stored()
        state = OSAllocatedUnfairLock(initialState: stored)
    }

    public var styles: [StudioStyle] { state.withLock { $0.styles } }

    public var defaultStyleID: UUID? { state.withLock { $0.defaultID } }

    public var defaultStyle: StudioStyle? {
        state.withLock { stored in stored.styles.first { $0.id == stored.defaultID } }
    }

    /// Saves the look of `project`'s edit as a new style (or replaces the style with the same name).
    @discardableResult
    public func save(name: String, from project: StudioProject) throws -> StudioStyle {
        let existing = styles.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        var style = StudioStyle(id: existing?.id ?? UUID(), name: name, edit: project.edit)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Saving over a style replaces its images; new names make sure projects pick up the new pictures.
        if let existing { removeImages(of: existing) }
        style.backgroundImage = try storeImage(project.edit.backgroundImage, from: project, prefix: "\(style.id)-background")
        style.intro.logo = try storeImage(project.edit.intro.logo, from: project, prefix: "\(style.id)-intro")
        style.outro.logo = try storeImage(project.edit.outro.logo, from: project, prefix: "\(style.id)-outro")
        let saved = style
        try update { stored in
            if let index = stored.styles.firstIndex(where: { $0.id == saved.id }) {
                stored.styles[index] = saved
            } else {
                stored.styles.append(saved)
            }
        }
        return saved
    }

    /// Applies `style` to the project's edit, copying the images it uses into the project.
    public func apply(_ style: StudioStyle, to project: inout StudioProject) throws {
        var edit = project.edit
        style.apply(to: &edit)
        edit.backgroundImage = try importImage(style.backgroundImage, into: project)
        edit.intro.logo = try importImage(style.intro.logo, into: project)
        edit.outro.logo = try importImage(style.outro.logo, into: project)
        if edit.backgroundImage == "desktop.jpg", !project.manifest.hasDesktopBackground { edit.backgroundImage = nil }
        project.edit = edit
    }

    public func setDefault(_ id: UUID?) throws {
        try update { $0.defaultID = id }
    }

    public func rename(_ id: UUID, to name: String) throws {
        try update { stored in
            if let index = stored.styles.firstIndex(where: { $0.id == id }) { stored.styles[index].name = name }
        }
    }

    public func delete(_ id: UUID) throws {
        guard let style = styles.first(where: { $0.id == id }) else { return }
        removeImages(of: style)
        try update { stored in
            stored.styles.removeAll { $0.id == id }
            if stored.defaultID == id { stored.defaultID = nil }
        }
    }

    private func removeImages(of style: StudioStyle) {
        for name in [style.backgroundImage, style.intro.logo, style.outro.logo].compactMap({ $0 }) where name != "desktop.jpg" {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private func update(_ change: @Sendable (inout Stored) -> Void) throws {
        let data = try state.withLock { stored -> Data in
            change(&stored)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(stored)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("styles.json"), options: .atomic)
    }

    private func storeImage(_ name: String?, from project: StudioProject, prefix: String) throws -> String? {
        guard let name else { return nil }
        // The desktop picture belongs to each recording.
        if name == "desktop.jpg" { return name }
        let source = project.assetURL(name)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let stored = "\(prefix)-\(UUID().uuidString.prefix(8)).\(source.pathExtension)"
        let destination = directory.appendingPathComponent(stored)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        return stored
    }

    private func importImage(_ name: String?, into project: StudioProject) throws -> String? {
        guard let name else { return nil }
        if name == "desktop.jpg" { return name }
        let source = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let imported = "style-" + name
        let destination = project.assetURL(imported)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        return imported
    }
}
