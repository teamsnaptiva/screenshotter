import AppKit
import CoreMedia
import OSLog

/// Records pointer movement, clicks, keystrokes and cursor sprites of a studio recording into `events.jsonl`.
///
/// Positions are normalized to the recorded content using `contentFrame`, which a window recording updates as the
/// window moves. Events are buffered and appended to the file about once a second.
@MainActor
final class EventRecorder {
    private let timeline: SharedTimeline
    private let directory: URL
    private let contentFrame: () -> CGRect
    private let monitor: InputMonitor
    private var handle: FileHandle?
    private var buffer = Data()
    private var flushTimer: Timer?
    private var cursorTimer: Timer?
    private var lastPointer: CGPoint?
    private var lastCursorHash: Int?
    private var lastCursorID: String?
    private(set) var sprites: [String: CursorSprite] = [:]
    private let encoder = JSONEncoder()
    private let logger = Logger(subsystem: "dev.screenshotter.RecordingKit", category: "Events")

    /// - Parameter contentFrame: AppKit global frame of the recorded content, queried for every event.
    init(timeline: SharedTimeline, directory: URL, keystrokeFilter: KeystrokeFilter?, contentFrame: @escaping () -> CGRect) {
        self.timeline = timeline
        self.directory = directory
        self.contentFrame = contentFrame
        monitor = InputMonitor(keystrokeFilter: keystrokeFilter, samplesPointer: true)
    }

    func start() throws {
        let url = StudioProject.eventsURL(in: directory)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("cursors", isDirectory: true), withIntermediateDirectories: true)
        monitor.onPointerSample = { [weak self] point, hostTime in self?.pointer(point, hostTime: hostTime) }
        monitor.onClick = { [weak self] click in self?.click(click) }
        monitor.onKeystroke = { [weak self] keystroke in self?.keystroke(keystroke) }
        monitor.start()
        flushTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        let cursorTimer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCursor() }
        }
        RunLoop.main.add(cursorTimer, forMode: .common)
        self.cursorTimer = cursorTimer
        checkCursor()
    }

    /// Stops recording events and closes the file.
    func stop() {
        monitor.stop()
        flushTimer?.invalidate()
        cursorTimer?.invalidate()
        flush()
        try? handle?.close()
        handle = nil
    }

    private func movieTime(_ hostSeconds: Double) -> Double? {
        timeline.movieTime(forHostTime: CMTime(seconds: hostSeconds, preferredTimescale: 1_000_000_000))?.seconds
    }

    private func normalized(_ point: CGPoint) -> (Double, Double)? {
        let frame = contentFrame()
        guard frame.width > 0, frame.height > 0 else { return nil }
        // AppKit y grows upward; the movie's grows downward.
        return (Double((point.x - frame.minX) / frame.width), Double((frame.maxY - point.y) / frame.height))
    }

    private func pointer(_ point: CGPoint, hostTime: Double) {
        guard point != lastPointer, let t = movieTime(hostTime), let (x, y) = normalized(point) else { return }
        lastPointer = point
        append(RecordingEvent(t: t, kind: .pointer, x: x, y: y))
    }

    private func click(_ click: PointerClick) {
        guard let t = movieTime(click.hostTime), let (x, y) = normalized(click.location) else { return }
        append(RecordingEvent(t: t, kind: click.isDown ? .click : .release, x: x, y: y, button: click.button))
    }

    private func keystroke(_ keystroke: Keystroke) {
        guard let t = movieTime(keystroke.hostTime) else { return }
        append(RecordingEvent(t: t, kind: .key, label: keystroke.label))
    }

    /// Saves the current system cursor as a sprite when it changes (arrow, I-beam, hand…).
    private func checkCursor() {
        let cursor = NSCursor.currentSystem ?? NSCursor.arrow
        let image = cursor.image
        guard let tiff = image.tiffRepresentation else { return }
        var hasher = Hasher()
        hasher.combine(tiff)
        hasher.combine(cursor.hotSpot.x)
        hasher.combine(cursor.hotSpot.y)
        let hash = hasher.finalize()
        guard hash != lastCursorHash else { return }
        lastCursorHash = hash
        let id = String(UInt(bitPattern: hash), radix: 36)
        if sprites[id] == nil {
            guard let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else { return }
            do {
                try png.write(to: directory.appendingPathComponent("cursors/\(id).png"), options: .atomic)
                let sprite = CursorSprite(
                    id: id, width: image.size.width, height: image.size.height, hotSpotX: cursor.hotSpot.x, hotSpotY: cursor.hotSpot.y)
                // The description is saved right away so an interrupted recording can still be recovered.
                try encoder.encode(sprite).write(to: directory.appendingPathComponent("cursors/\(id).json"), options: .atomic)
                sprites[id] = sprite
            } catch {
                logger.error("Could not save a cursor sprite: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        guard id != lastCursorID else { return }
        lastCursorID = id
        // Before the first frame the change still matters: it is the cursor the movie starts with.
        let t = movieTime(HostClock.now.seconds) ?? 0
        append(RecordingEvent(t: t, kind: .cursor, cursor: id))
    }

    private func append(_ event: RecordingEvent) {
        guard let line = try? encoder.encode(event) else { return }
        buffer.append(line)
        buffer.append(UInt8(ascii: "\n"))
    }

    private func flush() {
        guard !buffer.isEmpty, let handle else { return }
        do {
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        } catch {
            logger.error("Could not write events: \(error.localizedDescription, privacy: .public)")
        }
    }
}
