import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// A frozen image of one display.
public struct DisplaySnapshot: @unchecked Sendable {
    public var displayID: CGDirectDisplayID
    /// AppKit global frame of the display, in points.
    public var frame: CGRect
    /// Pixels per point of `image`.
    public var scale: CGFloat
    public var image: CGImage
    public var capturedAt: Date

    public init(displayID: CGDirectDisplayID, frame: CGRect, scale: CGFloat, image: CGImage, capturedAt: Date = Date()) {
        self.displayID = displayID
        self.frame = frame
        self.scale = scale
        self.image = image
        self.capturedAt = capturedAt
    }

    /// The display's size in points.
    public var pointSize: CGSize { frame.size }
}

/// A resolved stream source: what to capture and how large it is.
public struct StreamTarget: @unchecked Sendable {
    public let filter: SCContentFilter
    /// The display being recorded, or nil for a window recording.
    public let displayID: CGDirectDisplayID?
    /// The window being recorded, or nil for a display or area recording.
    public let windowID: CGWindowID?
    /// Part of the display to record, in display-local points (top-left origin); nil records all of it.
    public let sourceRect: CGRect?
    /// Size of the recorded content in points.
    public let pointSize: CGSize
    /// Pixels per point of the content.
    public let scale: CGFloat
    /// AppKit frame of the display the content is on.
    public let screenFrame: CGRect

    public init(
        filter: SCContentFilter, displayID: CGDirectDisplayID?, windowID: CGWindowID?, sourceRect: CGRect?, pointSize: CGSize, scale: CGFloat,
        screenFrame: CGRect
    ) {
        self.filter = filter
        self.displayID = displayID
        self.windowID = windowID
        self.sourceRect = sourceRect
        self.pointSize = pointSize
        self.scale = scale
        self.screenFrame = screenFrame
    }

    /// Native size of the content in pixels.
    public var pixelSize: CGSize { CGSize(width: (pointSize.width * scale).rounded(), height: (pointSize.height * scale).rounded()) }
}

public enum CaptureError: LocalizedError, Equatable {
    case permissionDenied
    case displayNotFound
    case windowNotFound
    case emptyRegion
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "Screen Recording permission is required."
        case .displayNotFound: "The display is no longer available."
        case .windowNotFound: "The window is no longer available."
        case .emptyRegion: "The selected region is empty."
        case .captureFailed(let reason): "Capture failed: \(reason)"
        }
    }
}

public extension NSScreen {
    /// The Core Graphics display identifier of the screen.
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

/// Captures displays, regions and windows with ScreenCaptureKit.
@MainActor
public final class ScreenCaptureService {
    private var cachedContent: SCShareableContent?
    private var cacheDate: Date = .distantPast
    private var screenObserver: NSObjectProtocol?

    /// Window numbers of the app's own windows that should still appear in captures (e.g. pinned screenshots).
    public var includedOwnWindowNumbers: () -> [Int] = { [] }

    public init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        }
    }

    /// Forgets cached shareable content (displays/windows).
    public func invalidate() {
        cachedContent = nil
        cacheDate = .distantPast
    }

    /// Loads shareable content, reusing a recent result to keep the hotkey → overlay latency low.
    public func shareableContent(maxAge: TimeInterval = 2) async throws -> SCShareableContent {
        if let cachedContent, Date().timeIntervalSince(cacheDate) < maxAge {
            return cachedContent
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            cachedContent = content
            cacheDate = Date()
            return content
        } catch {
            if !ScreenPermission.isGranted { throw CaptureError.permissionDenied }
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// Pre-loads shareable content so the next capture starts faster.
    public func warmUp() {
        guard ScreenPermission.isGranted else { return }
        Task { _ = try? await shareableContent(maxAge: 0) }
    }

    /// Captures every connected display at the same moment.
    public func captureAllDisplays(showsCursor: Bool) async throws -> [DisplaySnapshot] {
        guard ScreenPermission.isGranted else { throw CaptureError.permissionDenied }
        let content = try await shareableContent()
        let screens = NSScreen.screens
        let filterExclusions = ownExclusions(in: content)

        var requests: [(SCDisplay, NSScreen)] = []
        for screen in screens {
            if let display = content.displays.first(where: { $0.displayID == screen.displayID }) {
                requests.append((display, screen))
            }
        }
        if requests.isEmpty {
            // Displays changed since the cache was filled; retry once with fresh content.
            invalidate()
            let fresh = try await shareableContent(maxAge: 0)
            for screen in screens {
                if let display = fresh.displays.first(where: { $0.displayID == screen.displayID }) {
                    requests.append((display, screen))
                }
            }
        }
        guard !requests.isEmpty else { throw CaptureError.displayNotFound }

        return try await withThrowingTaskGroup(of: DisplaySnapshot.self) { group in
            for (display, screen) in requests {
                let frame = screen.frame
                let scale = screen.backingScaleFactor
                let filter = SCContentFilter(display: display, excludingApplications: filterExclusions.apps, exceptingWindows: filterExclusions.windows)
                let configuration = Self.configuration(pointSize: frame.size, scale: scale, showsCursor: showsCursor)
                let displayID = display.displayID
                group.addTask {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                    return DisplaySnapshot(displayID: displayID, frame: frame, scale: scale, image: image)
                }
            }
            var snapshots: [DisplaySnapshot] = []
            for try await snapshot in group { snapshots.append(snapshot) }
            return snapshots.sorted { lhs, rhs in
                (screens.firstIndex { $0.displayID == lhs.displayID } ?? 0) < (screens.firstIndex { $0.displayID == rhs.displayID } ?? 0)
            }
        }
    }

    /// Captures a region (screen-local points) of one display. Used by scrolling capture and "repeat last region".
    public func captureRegion(
        _ localRect: CGRect, displayID: CGDirectDisplayID, showsCursor: Bool = false, excludeOwnWindows: Bool = true
    ) async throws -> CGImage {
        guard ScreenPermission.isGranted else { throw CaptureError.permissionDenied }
        guard localRect.width >= 1, localRect.height >= 1 else { throw CaptureError.emptyRegion }
        guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        let content = try await shareableContent(maxAge: 5)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        let exclusions = excludeOwnWindows ? ownExclusions(in: content, includePinned: false) : (apps: [], windows: [])
        let filter = SCContentFilter(display: display, excludingApplications: exclusions.apps, exceptingWindows: exclusions.windows)
        let scale = screen.backingScaleFactor
        let bounded = localRect.intersection(CGRect(origin: .zero, size: screen.frame.size))
        guard !bounded.isNull, bounded.width >= 1 else { throw CaptureError.emptyRegion }
        let configuration = Self.configuration(pointSize: bounded.size, scale: scale, showsCursor: showsCursor)
        configuration.sourceRect = bounded
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// Captures a single window independent of what covers it, optionally including its shadow.
    public func captureWindow(_ windowID: CGWindowID, includeShadow: Bool) async throws -> (image: CGImage, scale: CGFloat) {
        guard ScreenPermission.isGranted else { throw CaptureError.permissionDenied }
        var content = try await shareableContent(maxAge: 0.5)
        if !content.windows.contains(where: { $0.windowID == windowID }) {
            content = try await shareableContent(maxAge: 0)
        }
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw CaptureError.windowNotFound }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        configuration.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = !includeShadow
        configuration.shouldBeOpaque = false
        configuration.capturesAudio = false
        configuration.captureResolution = .best
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return (image, scale)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    // MARK: - Streams

    /// Resolves a display (optionally a part of it) into a stream filter. The app's own windows are excluded except
    /// those in `includedWindowNumbers` (camera bubble and effect overlays that belong in the recording).
    public func streamTarget(displayID: CGDirectDisplayID, localRect: CGRect?, includedWindowNumbers: [Int]) async throws -> StreamTarget {
        guard ScreenPermission.isGranted else { throw CaptureError.permissionDenied }
        guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        var content = try await shareableContent(maxAge: 0.5)
        if !content.displays.contains(where: { $0.displayID == displayID }) || !Self.containsAll(includedWindowNumbers, in: content) {
            content = try await shareableContent(maxAge: 0)
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        let filter = makeDisplayFilter(display: display, content: content, includedWindowNumbers: includedWindowNumbers)
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        var sourceRect: CGRect?
        if let localRect {
            let clipped = localRect.intersection(bounds)
            guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { throw CaptureError.emptyRegion }
            sourceRect = clipped
        }
        return StreamTarget(
            filter: filter, displayID: displayID, windowID: nil, sourceRect: sourceRect, pointSize: sourceRect?.size ?? bounds.size,
            scale: screen.backingScaleFactor, screenFrame: screen.frame)
    }

    /// Resolves a window into a stream filter that follows it wherever it moves and whatever covers it.
    public func streamTarget(windowID: CGWindowID) async throws -> StreamTarget {
        guard ScreenPermission.isGranted else { throw CaptureError.permissionDenied }
        var content = try await shareableContent(maxAge: 0.5)
        if !content.windows.contains(where: { $0.windowID == windowID }) {
            content = try await shareableContent(maxAge: 0)
        }
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw CaptureError.windowNotFound }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let screenFrame = NSScreen.screens.first { $0.frame.intersects(Self.appKitFrame(of: window.frame)) }?.frame ?? .zero
        return StreamTarget(
            filter: filter, displayID: nil, windowID: windowID, sourceRect: nil, pointSize: filter.contentRect.size, scale: scale,
            screenFrame: screenFrame)
    }

    /// A display filter for an updated set of included own windows (e.g. after the camera bubble appears).
    public func updatedDisplayFilter(displayID: CGDirectDisplayID, includedWindowNumbers: [Int]) async throws -> SCContentFilter {
        let content = try await shareableContent(maxAge: 0)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.displayNotFound }
        return makeDisplayFilter(display: display, content: content, includedWindowNumbers: includedWindowNumbers)
    }

    private func makeDisplayFilter(display: SCDisplay, content: SCShareableContent, includedWindowNumbers: [Int]) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        let included = Set(includedWindowNumbers)
        let excepted = content.windows.filter { included.contains(Int($0.windowID)) }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: excepted)
    }

    private static func containsAll(_ windowNumbers: [Int], in content: SCShareableContent) -> Bool {
        let known = Set(content.windows.map { Int($0.windowID) })
        return windowNumbers.allSatisfy { known.contains($0) }
    }

    /// Converts a Core Graphics (top-left origin) global frame into AppKit coordinates.
    private static func appKitFrame(of cgFrame: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: cgFrame.minX, y: primaryHeight - cgFrame.maxY, width: cgFrame.width, height: cgFrame.height)
    }

    // MARK: - Private

    private func ownExclusions(in content: SCShareableContent, includePinned: Bool = true) -> (apps: [SCRunningApplication], windows: [SCWindow]) {
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let ownApp = content.applications.first(where: { $0.processID == pid }) else { return ([], []) }
        guard includePinned else { return ([ownApp], []) }
        let included = Set(includedOwnWindowNumbers())
        let windows = content.windows.filter { included.contains(Int($0.windowID)) }
        return ([ownApp], windows)
    }

    private static func configuration(pointSize: CGSize, scale: CGFloat, showsCursor: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((pointSize.width * scale).rounded()))
        configuration.height = max(1, Int((pointSize.height * scale).rounded()))
        configuration.showsCursor = showsCursor
        configuration.capturesAudio = false
        configuration.scalesToFit = false
        configuration.captureResolution = .best
        return configuration
    }
}
