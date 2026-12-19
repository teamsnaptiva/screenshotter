import AnnotationKit
import CoreGraphics
import Foundation
import Observation

/// What a history entry holds.
public enum HistoryMediaKind: String, Codable, Sendable {
    /// A screenshot, kept in the history folder with its editable project.
    case image
    /// A screen recording; the movie stays where it was saved and the history keeps its poster frame.
    case video
    /// A studio recording project package, opened in the recording editor.
    case studioProject
}

/// One entry of the local capture history.
public struct HistoryItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var sourceApplication: String?
    public var savedFilePath: String?
    public var recognizedText: String?
    public var mediaKind: HistoryMediaKind
    /// Length of a recording in seconds.
    public var duration: Double?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        pixelWidth: Int,
        pixelHeight: Int,
        sourceApplication: String? = nil,
        savedFilePath: String? = nil,
        recognizedText: String? = nil,
        mediaKind: HistoryMediaKind = .image,
        duration: Double? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.sourceApplication = sourceApplication
        self.savedFilePath = savedFilePath
        self.recognizedText = recognizedText
        self.mediaKind = mediaKind
        self.duration = duration
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, pixelWidth, pixelHeight, sourceApplication, savedFilePath, recognizedText, mediaKind, duration
    }

    /// Decodes entries written before recordings existed as screenshots.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        pixelWidth = try c.decode(Int.self, forKey: .pixelWidth)
        pixelHeight = try c.decode(Int.self, forKey: .pixelHeight)
        sourceApplication = try c.decodeIfPresent(String.self, forKey: .sourceApplication)
        savedFilePath = try c.decodeIfPresent(String.self, forKey: .savedFilePath)
        recognizedText = try c.decodeIfPresent(String.self, forKey: .recognizedText)
        mediaKind = (try? c.decodeIfPresent(HistoryMediaKind.self, forKey: .mediaKind)) ?? .image
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
    }

    public var isRecording: Bool { mediaKind != .image }

    /// Whether a recording's file is still where it was saved.
    public var fileExists: Bool {
        guard let path = savedFilePath else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    public var savedFileURL: URL? { savedFilePath.map { URL(fileURLWithPath: $0) } }

    /// Whether the item matches a free-text search (OCR text, app name, saved filename).
    public func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let haystacks = [recognizedText, sourceApplication, savedFileURL?.lastPathComponent].compactMap { $0 }
        return haystacks.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// Persists captures locally (never uploaded) so they can be found, re-copied and re-edited later.
///
/// Layout: `<directory>/index.json` plus one folder per item containing `capture.png`, `thumbnail.jpg` and
/// `project.screenshotter` (the editable original).
@MainActor
@Observable
public final class HistoryStore {
    public private(set) var items: [HistoryItem] = []
    public let directory: URL

    /// Maximum number of items kept (0 = unlimited).
    public var maximumItems: Int = 500 { didSet { enforceRetention() } }
    /// Maximum age in days (0 = unlimited).
    public var maximumAgeDays: Int = 0 { didSet { enforceRetention() } }

    @ObservationIgnored private let fileManager = FileManager.default
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Screenshotter", isDirectory: true).appendingPathComponent("History", isDirectory: true)
    }

    public init(directory: URL = HistoryStore.defaultDirectory) {
        self.directory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Paths

    public func folder(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func imageURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("capture.png") }
    public func thumbnailURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("thumbnail.jpg") }
    public func projectURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("project.\(ProjectFile.fileExtension)") }
    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    // MARK: - Mutations

    /// Adds a capture. Files are written in the background; the item appears immediately.
    @discardableResult
    public func add(document: AnnotationDocument, flattened: CGImage, savedFileURL: URL?) -> HistoryItem {
        let item = HistoryItem(
            createdAt: document.createdAt,
            pixelWidth: flattened.width,
            pixelHeight: flattened.height,
            sourceApplication: document.sourceApplication,
            savedFilePath: savedFileURL?.path
        )
        items.insert(item, at: 0)
        let folder = folder(for: item.id)
        let imageURL = imageURL(for: item.id)
        let thumbnailURL = thumbnailURL(for: item.id)
        let projectURL = projectURL(for: item.id)
        let flattenedBox = ImageBox(flattened)
        let scale = document.scale
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try ImageEncoder.write(flattenedBox.image, to: imageURL, format: .png, pointScale: scale)
                if let thumbnail = ImageEncoder.thumbnail(of: flattenedBox.image, maxPixelSize: 480) {
                    try ImageEncoder.write(thumbnail, to: thumbnailURL, format: .jpeg, pointScale: 1, quality: 0.8)
                }
                try ProjectFile.write(document, to: projectURL)
            } catch {
                Log.general.error("Failed to write history item: \(error.localizedDescription, privacy: .public)")
            }
        }
        enforceRetention()
        scheduleSave()
        return item
    }

    /// Adds a screen recording. The movie (or studio project) stays at `fileURL`; the history keeps its poster frame.
    @discardableResult
    public func addRecording(
        fileURL: URL, kind: HistoryMediaKind, poster: CGImage?, pixelWidth: Int, pixelHeight: Int, duration: Double, createdAt: Date,
        sourceApplication: String?
    ) -> HistoryItem {
        let item = HistoryItem(
            createdAt: createdAt, pixelWidth: pixelWidth, pixelHeight: pixelHeight, sourceApplication: sourceApplication,
            savedFilePath: fileURL.path, mediaKind: kind, duration: duration)
        items.insert(item, at: 0)
        let folder = folder(for: item.id)
        let thumbnailURL = thumbnailURL(for: item.id)
        let posterBox = poster.map(ImageBox.init)
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let posterBox, let thumbnail = ImageEncoder.thumbnail(of: posterBox.image, maxPixelSize: 480) {
                    try ImageEncoder.write(thumbnail, to: thumbnailURL, format: .jpeg, pointScale: 1, quality: 0.8)
                }
            } catch {
                Log.general.error("Failed to write history item: \(error.localizedDescription, privacy: .public)")
            }
        }
        enforceRetention()
        scheduleSave()
        return item
    }

    public func setRecognizedText(_ text: String, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].recognizedText = text
        scheduleSave()
    }

    public func setSavedFile(_ url: URL?, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].savedFilePath = url?.path
        scheduleSave()
    }

    public func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        for id in ids { try? fileManager.removeItem(at: folder(for: id)) }
        scheduleSave()
    }

    public func removeAll() {
        remove(Set(items.map(\.id)))
    }

    public func item(withID id: UUID) -> HistoryItem? {
        items.first { $0.id == id }
    }

    public func search(_ query: String) -> [HistoryItem] {
        items.filter { $0.matches(query) }
    }

    /// Loads the editable document of an item.
    public func loadDocument(for id: UUID) throws -> AnnotationDocument {
        let project = projectURL(for: id)
        if fileManager.fileExists(atPath: project.path) {
            return try ProjectFile.read(from: project)
        }
        guard let loaded = ImageEncoder.load(contentsOf: imageURL(for: id)) else { throw ProjectFileError.missingImage }
        return AnnotationDocument(baseImage: loaded.image, scale: loaded.scale)
    }

    /// Loads the flattened image of an item.
    public func loadImage(for id: UUID) -> (image: CGImage, scale: CGFloat)? {
        ImageEncoder.load(contentsOf: imageURL(for: id))
    }

    /// Total bytes used on disk.
    public func diskUsage() -> Int64 {
        guard let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// Writes pending index changes immediately.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        writeIndex()
    }

    // MARK: - Persistence

    private func enforceRetention() {
        var expired = Set<UUID>()
        if maximumAgeDays > 0 {
            let cutoff = Date().addingTimeInterval(-Double(maximumAgeDays) * 86_400)
            expired.formUnion(items.filter { $0.createdAt < cutoff }.map(\.id))
        }
        if maximumItems > 0, items.count > maximumItems {
            expired.formUnion(items.suffix(from: maximumItems).map(\.id))
        }
        if !expired.isEmpty { remove(expired) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([HistoryItem].self, from: data) {
            items = decoded.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.writeIndex()
        }
    }

    private func writeIndex() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        do {
            try data.write(to: indexURL, options: .atomic)
        } catch {
            Log.general.error("Failed to write history index: \(error.localizedDescription, privacy: .public)")
        }
    }
}
