import AnnotationKit
import AppKit
import Observation
import SettingsKit

/// Callbacks from the model to the view that displays it.
@MainActor
public protocol AnnotationCanvasHost: AnyObject {
    /// The document changed; `rect` (document points) is the dirty area, or nil for everything.
    func canvasNeedsDisplay(_ rect: CGRect?)
    /// Inline text editing should start for the annotation.
    func canvasBeginTextEditing(_ id: UUID)
    /// Inline text editing should end (the model already committed the text).
    func canvasEndTextEditing()
}

/// An alignment guide shown while dragging with snapping.
public struct GuideLine: Equatable, Sendable {
    public enum Axis: Sendable { case vertical, horizontal }
    public var axis: Axis
    /// x for vertical guides, y for horizontal guides (document points).
    public var position: CGFloat
}

/// Interaction and editing logic shared by the capture overlay and the editor window.
///
/// The model works purely in document coordinates; hosts convert events and draw.
@MainActor
@Observable
public final class AnnotationEditorModel {
    public private(set) var document: AnnotationDocument
    public var tool: AnnotationTool {
        didSet {
            guard tool != oldValue else { return }
            if let allowedTools, !allowedTools.contains(tool) {
                tool = oldValue
                return
            }
            endTextEditing()
            if tool != .select { selection.removeAll() }
            settings.lastTool = tool
            host?.canvasNeedsDisplay(nil)
        }
    }
    public var selection: Set<UUID> = [] {
        didSet { if selection != oldValue { host?.canvasNeedsDisplay(nil) } }
    }
    public private(set) var editingTextID: UUID?
    public private(set) var history = UndoHistory()
    public private(set) var guides: [GuideLine] = []
    public private(set) var marqueeRect: CGRect?
    public var snappingEnabled = true
    /// Tools offered by this editor; nil offers every tool. Used by the video overlay editor, where tools that act on
    /// still pixels (blur, pixelate, magnifier) make no sense.
    public var allowedTools: Set<AnnotationTool>? {
        didSet {
            if let allowedTools, !allowedTools.contains(tool) { tool = .select }
        }
    }
    /// Annotations can only be created inside this rect (the overlay selection or the editor crop); nil = image bounds.
    public var drawingBounds: CGRect?
    public private(set) var isInteracting = false

    /// Called after every committed change (used for autosave and toolbar state).
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored public weak var host: AnnotationCanvasHost?
    @ObservationIgnored public let settings: AppSettings

    private enum Drag {
        case none
        case creating(id: UUID, start: CGPoint)
        case moving(ids: [UUID], start: CGPoint, originals: [UUID: Annotation])
        case resizing(id: UUID, handle: HandleKind, original: Annotation)
        case marquee(start: CGPoint, additive: Bool, initialSelection: Set<UUID>)
    }

    @ObservationIgnored private var drag: Drag = .none
    @ObservationIgnored private var stateBeforeInteraction: DocumentState?
    @ObservationIgnored private var lastCoalesced: (key: String, date: Date)?

    public static let pasteboardType = NSPasteboard.PasteboardType("dev.screenshotter.annotations")

    public init(document: AnnotationDocument, settings: AppSettings = .shared, tool: AnnotationTool? = nil) {
        self.document = document
        self.settings = settings
        self.tool = tool ?? settings.lastTool
    }

    // MARK: - Derived state

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }
    public var hasAnnotations: Bool { !document.annotations.isEmpty }

    public var selectedAnnotations: [Annotation] {
        document.annotations.filter { selection.contains($0.id) }
    }

    /// The single selected annotation, if exactly one is selected.
    public var singleSelection: Annotation? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return document.annotation(withID: id)
    }

    /// The tool whose style the toolbar currently shows.
    public var styleTargetTool: AnnotationTool {
        if let single = singleSelection { return AnnotationTool(kind: single.kind) }
        return tool
    }

    /// Style shown in the toolbar: the selected annotation's, or the active tool's default.
    public var displayedStyle: AnnotationStyle {
        singleSelection?.style ?? settings.values.style(for: tool)
    }

    public var displayedCapabilities: StyleCapabilities {
        if let single = singleSelection {
            if single.kind == .image { return [.opacity, .shadow] }
            if single.kind == .spotlight { return [.cornerRadius, .opacity] }
            return AnnotationTool(kind: single.kind).styleCapabilities
        }
        if !selection.isEmpty { return [.color, .opacity, .shadow] }
        return tool.styleCapabilities
    }

    private var effectiveBounds: CGRect { drawingBounds ?? document.imageBounds }

    // MARK: - Document replacement

    /// Replaces the whole document (e.g. after cropping the base image), clearing history if requested.
    public func replaceDocument(_ document: AnnotationDocument, resetHistory: Bool) {
        endTextEditing()
        self.document = document
        selection = selection.filter { id in document.annotations.contains { $0.id == id } }
        if resetHistory { history.removeAll() }
        host?.canvasNeedsDisplay(nil)
        onChange?()
    }

    // MARK: - Hit testing

    /// Annotations in hit-test priority (top-most first), matching the renderer's paint order.
    private var hitTestOrder: [Annotation] {
        let visible = document.annotations.filter { !$0.isHidden }
        let regular = visible.filter { !$0.shape.isRedaction && $0.kind != .spotlight }
        let spotlights = visible.filter { $0.kind == .spotlight }
        let redactions = visible.filter { $0.shape.isRedaction }
        var ordered: [Annotation] = Array(regular.reversed())
        ordered.append(contentsOf: spotlights.reversed())
        ordered.append(contentsOf: redactions.reversed())
        return ordered
    }

    public func hitTest(_ point: CGPoint, tolerance: CGFloat) -> Annotation? {
        hitTestOrder.first { $0.contains(point, tolerance: tolerance) }
    }

    /// The handle under `point` among selected, unlocked annotations.
    public func handle(at point: CGPoint, tolerance: CGFloat) -> (id: UUID, kind: HandleKind)? {
        guard selection.count == 1, let annotation = singleSelection, !annotation.isLocked, !annotation.isHidden else { return nil }
        let radius = max(tolerance * 1.6, 5)
        for handle in annotation.handles.reversed() where handle.point.distance(to: point) <= radius {
            return (annotation.id, handle.kind)
        }
        return nil
    }

    /// Cursor to show at `point`.
    public func cursor(at point: CGPoint, tolerance: CGFloat) -> NSCursor {
        if let handle = handle(at: point, tolerance: tolerance) {
            return Self.cursor(for: handle.kind)
        }
        if let hit = hitTest(point, tolerance: tolerance), !hit.isLocked, allowsMovingExisting {
            if hit.kind == .text, tool == .text { return .iBeam }
            return .openHand
        }
        switch tool {
        case .select: return .arrow
        case .text: return .iBeam
        default: return .crosshair
        }
    }

    /// Whether clicking an existing annotation with the current tool selects/moves it instead of drawing.
    private var allowsMovingExisting: Bool {
        tool != .pen && tool != .highlighter
    }

    static func cursor(for handle: HandleKind) -> NSCursor {
        switch handle {
        case .left, .right: .resizeLeftRight
        case .top, .bottom: .resizeUpDown
        case .start, .end, .control: .crosshair
        case .topLeft, .bottomRight, .topRight, .bottomLeft: .crosshair
        }
    }

    // MARK: - Mouse interaction

    /// Handles a mouse-down. Returns false when the model did not consume the event.
    @discardableResult
    public func mouseDown(at point: CGPoint, modifiers: NSEvent.ModifierFlags, clickCount: Int, tolerance: CGFloat) -> Bool {
        if editingTextID != nil {
            if let id = editingTextID, let annotation = document.annotation(withID: id), annotation.contains(point, tolerance: tolerance) {
                return true
            }
            endTextEditing()
            if tool == .text { return true }
        }
        stateBeforeInteraction = document.state
        isInteracting = true
        guides = []

        if let handle = handle(at: point, tolerance: tolerance), let annotation = document.annotation(withID: handle.id) {
            drag = .resizing(id: handle.id, handle: handle.kind, original: annotation)
            return true
        }

        if allowsMovingExisting, let hit = hitTest(point, tolerance: tolerance) {
            if hit.kind == .text, clickCount >= 2 || tool == .text {
                if !hit.isLocked {
                    selection = [hit.id]
                    beginTextEditing(hit.id, isNew: false)
                }
                drag = .none
                isInteracting = false
                return true
            }
            if modifiers.contains(.shift) {
                if selection.contains(hit.id) { selection.remove(hit.id) } else { selection.insert(hit.id) }
            } else if !selection.contains(hit.id) {
                selection = [hit.id]
            }
            let ids = document.annotations.filter { selection.contains($0.id) && !$0.isLocked }.map(\.id)
            var originals: [UUID: Annotation] = [:]
            for id in ids { originals[id] = document.annotation(withID: id) }
            drag = ids.isEmpty ? .none : .moving(ids: ids, start: point, originals: originals)
            return true
        }

        if tool == .select {
            drag = .marquee(start: point, additive: modifiers.contains(.shift), initialSelection: modifiers.contains(.shift) ? selection : [])
            if !modifiers.contains(.shift) { selection.removeAll() }
            return true
        }

        guard effectiveBounds.insetBy(dx: -1, dy: -1).contains(point) else {
            selection.removeAll()
            isInteracting = false
            return false
        }
        selection.removeAll()
        beginCreating(at: clamp(point))
        return true
    }

    public func mouseDragged(to rawPoint: CGPoint, modifiers: NSEvent.ModifierFlags) {
        switch drag {
        case .none:
            break
        case .creating(let id, let start):
            updateCreating(id: id, start: start, current: clamp(rawPoint), modifiers: modifiers)
        case .moving(let ids, let start, let originals):
            var delta = rawPoint - start
            if modifiers.contains(.shift) {
                if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 }
            }
            let movingBounds = originals.values.reduce(CGRect.null) { $0.union($1.bounds) }
            if snappingEnabled, !modifiers.contains(.command) {
                (delta, guides) = snap(delta: delta, movingBounds: movingBounds, excluding: Set(ids))
            } else {
                guides = []
            }
            mutateAnnotations { annotations in
                for index in annotations.indices {
                    if let original = originals[annotations[index].id] {
                        annotations[index] = original.moved(by: delta)
                    }
                }
            }
            host?.canvasNeedsDisplay(nil)
        case .resizing(let id, let handle, let original):
            let resized = original.resized(handle: handle, to: rawPoint, constrain: modifiers.contains(.shift))
            replace(id: id, with: resized)
        case .marquee(let start, _, let initial):
            let rect = CGRect(corner: start, corner: rawPoint)
            marqueeRect = rect
            let inside = Set(document.annotations.filter { !$0.isHidden && rect.intersects($0.bounds) }.map(\.id))
            selection = initial.union(inside)
            host?.canvasNeedsDisplay(nil)
        }
    }

    public func mouseUp(at point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        defer {
            drag = .none
            isInteracting = false
            guides = []
            marqueeRect = nil
            host?.canvasNeedsDisplay(nil)
        }
        switch drag {
        case .creating(let id, _):
            finishCreating(id: id)
        case .marquee:
            break
        case .none, .moving, .resizing:
            break
        }
        commitInteraction()
    }

    /// Cancels an in-progress drag, restoring the state from before it began.
    public func cancelInteraction() {
        if let before = stateBeforeInteraction, isInteracting {
            document.state = before
        }
        drag = .none
        isInteracting = false
        guides = []
        marqueeRect = nil
        stateBeforeInteraction = nil
        host?.canvasNeedsDisplay(nil)
    }

    // MARK: - Creating

    private func beginCreating(at point: CGPoint) {
        let style = settings.values.style(for: tool)
        let shape: AnnotationShape
        switch tool {
        case .select: return
        case .pen: shape = .freehand([point])
        case .highlighter: shape = .highlighter([point])
        case .line: shape = .line(start: point, end: point)
        case .arrow: shape = .arrow(start: point, end: point, control: nil)
        case .ruler: shape = .ruler(start: point, end: point)
        case .rectangle: shape = .rectangle(CGRect(origin: point, size: .zero))
        case .ellipse: shape = .ellipse(CGRect(origin: point, size: .zero))
        case .blur: shape = .blur(CGRect(origin: point, size: .zero))
        case .pixelate: shape = .pixelate(CGRect(origin: point, size: .zero))
        case .spotlight: shape = .spotlight(CGRect(origin: point, size: .zero), elliptical: false)
        case .magnifier: shape = .magnifier(CGRect(origin: point, size: .zero))
        case .counter: shape = .counter(center: point, number: document.nextCounterNumber)
        case .stamp: shape = .stamp(center: point, symbol: settings.lastStamp)
        case .text:
            let frame = TextLayout.frame(origin: .zero, string: "", style: style)
            let origin = CGPoint(x: point.x - 4, y: point.y - frame.height / 2)
            let annotation = Annotation(shape: .text(origin: origin, string: ""), style: style)
            appendWithoutRecording(annotation)
            selection = [annotation.id]
            drag = .none
            isInteracting = false
            beginTextEditing(annotation.id, isNew: true)
            return
        }
        let annotation = Annotation(shape: shape, style: style)
        appendWithoutRecording(annotation)
        drag = .creating(id: annotation.id, start: point)
    }

    private func updateCreating(id: UUID, start: CGPoint, current: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard var annotation = document.annotation(withID: id) else { return }
        let constrain = modifiers.contains(.shift)
        let fromCenter = modifiers.contains(.option)
        func rect(square: Bool = false) -> CGRect {
            var end = current
            if square || constrain { end = Geometry.squareCorner(anchor: start, point: end) }
            if fromCenter {
                let delta = end - start
                return CGRect(corner: start - delta, corner: end)
            }
            return CGRect(corner: start, corner: end)
        }
        switch annotation.shape {
        case .freehand(var points):
            if constrain {
                points = [start, Geometry.constrainAngle(from: start, to: current)]
            } else if let last = points.last, last.distance(to: current) >= 0.75 {
                points.append(current)
            }
            annotation.shape = .freehand(points)
        case .highlighter(var points):
            if constrain {
                points = [start, Geometry.constrainAngle(from: start, to: current)]
            } else if let last = points.last, last.distance(to: current) >= 0.75 {
                points.append(current)
            }
            annotation.shape = .highlighter(points)
        case .line:
            annotation.shape = .line(start: start, end: constrain ? Geometry.constrainAngle(from: start, to: current) : current)
        case .arrow:
            annotation.shape = .arrow(start: start, end: constrain ? Geometry.constrainAngle(from: start, to: current) : current, control: nil)
        case .ruler:
            annotation.shape = .ruler(start: start, end: constrain ? Geometry.constrainAngle(from: start, to: current) : current)
        case .rectangle: annotation.shape = .rectangle(rect())
        case .ellipse: annotation.shape = .ellipse(rect())
        case .blur: annotation.shape = .blur(rect())
        case .pixelate: annotation.shape = .pixelate(rect())
        case .spotlight(_, let elliptical): annotation.shape = .spotlight(rect(), elliptical: elliptical)
        case .magnifier: annotation.shape = .magnifier(rect(square: true))
        case .counter(_, let number): annotation.shape = .counter(center: current, number: number)
        case .stamp(_, let symbol): annotation.shape = .stamp(center: current, symbol: symbol)
        case .text, .image: break
        }
        replace(id: id, with: annotation)
    }

    private func finishCreating(id: UUID) {
        guard var annotation = document.annotation(withID: id) else { return }
        let tooSmall: Bool
        switch annotation.shape {
        case .rectangle(let r), .ellipse(let r), .blur(let r), .pixelate(let r), .spotlight(let r, _), .magnifier(let r):
            tooSmall = r.width < 4 || r.height < 4
        case .line(let s, let e), .arrow(let s, let e, _), .ruler(let s, let e):
            tooSmall = s.distance(to: e) < 4
        case .freehand(let points):
            tooSmall = false
            annotation.shape = .freehand(Geometry.simplify(points, minimumDistance: 1.2))
            replace(id: id, with: annotation)
        case .highlighter(let points):
            tooSmall = false
            annotation.shape = .highlighter(Geometry.simplify(points, minimumDistance: 1.2))
            replace(id: id, with: annotation)
        case .counter, .stamp, .text, .image:
            tooSmall = false
        }
        if tooSmall {
            removeWithoutRecording(id)
        } else if tool == .counter || tool == .stamp || tool == .pen || tool == .highlighter {
            // Keep drawing tools ready for the next stroke without showing selection chrome.
            selection.removeAll()
        } else {
            selection = [id]
        }
    }

    // MARK: - Text editing

    public func beginTextEditing(_ id: UUID, isNew: Bool) {
        if !isNew { stateBeforeInteraction = document.state }
        editingTextID = id
        host?.canvasBeginTextEditing(id)
        host?.canvasNeedsDisplay(nil)
    }

    /// Live update while typing (not recorded until editing ends).
    public func updateEditingText(_ string: String) {
        guard let id = editingTextID, var annotation = document.annotation(withID: id),
            case .text(let origin, _) = annotation.shape
        else { return }
        annotation.shape = .text(origin: origin, string: string)
        replace(id: id, with: annotation)
    }

    /// Ends inline editing, deleting the annotation if it is empty.
    public func endTextEditing() {
        guard let id = editingTextID else { return }
        editingTextID = nil
        if let annotation = document.annotation(withID: id), case .text(_, let string) = annotation.shape,
            string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            removeWithoutRecording(id)
            selection.remove(id)
        }
        host?.canvasEndTextEditing()
        if let before = stateBeforeInteraction, before != document.state {
            history.record(before)
            onChange?()
        }
        stateBeforeInteraction = nil
        host?.canvasNeedsDisplay(nil)
    }

    // MARK: - Commands

    public func undo() {
        endTextEditing()
        guard let previous = history.undo(current: document.state) else { return }
        document.state = previous
        selection = selection.filter { id in document.annotations.contains { $0.id == id } }
        host?.canvasNeedsDisplay(nil)
        onChange?()
    }

    public func redo() {
        endTextEditing()
        guard let next = history.redo(current: document.state) else { return }
        document.state = next
        selection = selection.filter { id in document.annotations.contains { $0.id == id } }
        host?.canvasNeedsDisplay(nil)
        onChange?()
    }

    /// Applies `change` to the document as one undoable step.
    ///
    /// Changes sharing a `coalescingKey` within one second (slider drags, color panel updates) collapse into a
    /// single undo step.
    public func perform(coalescingKey: String? = nil, _ change: (inout AnnotationDocument) -> Void) {
        let before = document.state
        change(&document)
        guard document.state != before else { return }
        let now = Date()
        if let key = coalescingKey, let last = lastCoalesced, last.key == key, now.timeIntervalSince(last.date) < 1 {
            // Same continuous gesture: keep the undo step recorded at its start.
        } else {
            history.record(before)
        }
        lastCoalesced = coalescingKey.map { (key: $0, date: now) }
        host?.canvasNeedsDisplay(nil)
        onChange?()
    }

    public func add(_ annotation: Annotation, select: Bool = true) {
        perform { $0.annotations.append(annotation) }
        if select { selection = [annotation.id] }
    }

    public func deleteSelection() {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform { $0.annotations.removeAll { ids.contains($0.id) && !$0.isLocked } }
        selection.removeAll()
    }

    public func duplicateSelection() {
        let copies = selectedAnnotations.map { annotation -> Annotation in
            var copy = annotation.moved(by: CGPoint(x: 12, y: 12))
            copy.id = UUID()
            copy.isLocked = false
            return copy
        }
        guard !copies.isEmpty else { return }
        perform { $0.annotations.append(contentsOf: copies) }
        selection = Set(copies.map(\.id))
    }

    public func selectAll() {
        tool = .select
        selection = Set(document.annotations.filter { !$0.isHidden }.map(\.id))
    }

    public func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform { document in
            for index in document.annotations.indices where ids.contains(document.annotations[index].id) && !document.annotations[index].isLocked {
                document.annotations[index] = document.annotations[index].moved(by: CGPoint(x: dx, y: dy))
            }
        }
    }

    public func bringSelectionToFront() {
        let ids = selection
        perform { document in
            let moving = document.annotations.filter { ids.contains($0.id) }
            document.annotations.removeAll { ids.contains($0.id) }
            document.annotations.append(contentsOf: moving)
        }
    }

    public func sendSelectionToBack() {
        let ids = selection
        perform { document in
            let moving = document.annotations.filter { ids.contains($0.id) }
            document.annotations.removeAll { ids.contains($0.id) }
            document.annotations.insert(contentsOf: moving, at: 0)
        }
    }

    /// Moves the annotation at `source` offsets to `destination` (layer list drag & drop, top-most first ordering).
    public func moveLayers(fromOffsets source: IndexSet, toOffset destination: Int) {
        perform { document in
            var reversed = Array(document.annotations.reversed())
            let moving = source.map { reversed[$0] }
            let adjustedDestination = destination - source.filter { $0 < destination }.count
            for index in source.sorted(by: >) { reversed.remove(at: index) }
            reversed.insert(contentsOf: moving, at: max(0, min(reversed.count, adjustedDestination)))
            document.annotations = reversed.reversed()
        }
    }

    public func setHidden(_ hidden: Bool, for id: UUID) {
        perform { document in
            if let index = document.index(of: id) { document.annotations[index].isHidden = hidden }
        }
        if hidden { selection.remove(id) }
    }

    public func setLocked(_ locked: Bool, for id: UUID) {
        perform { document in
            if let index = document.index(of: id) { document.annotations[index].isLocked = locked }
        }
    }

    /// Changes style: applies to the selection when there is one, and always updates the tool default.
    public func updateStyle(_ transform: (inout AnnotationStyle) -> Void) {
        if !selection.isEmpty {
            let ids = selection
            let key = "style:" + ids.map(\.uuidString).sorted().joined(separator: ",")
            perform(coalescingKey: key) { document in
                for index in document.annotations.indices where ids.contains(document.annotations[index].id) {
                    transform(&document.annotations[index].style)
                }
            }
            if let single = singleSelection {
                let tool = AnnotationTool(kind: single.kind)
                if tool != .select { settings.setStyle(single.style, for: tool) }
            }
        } else {
            var style = settings.values.style(for: tool)
            transform(&style)
            settings.setStyle(style, for: tool)
        }
    }

    /// Changes the emoji used by the stamp tool (and the selected stamp, if any).
    public func setStampSymbol(_ symbol: String) {
        settings.lastStamp = symbol
        let ids = selection
        perform { document in
            for index in document.annotations.indices where ids.contains(document.annotations[index].id) {
                if case .stamp(let center, _) = document.annotations[index].shape {
                    document.annotations[index].shape = .stamp(center: center, symbol: symbol)
                }
            }
        }
    }

    /// Toggles spotlight shape between rectangle and ellipse for the selection.
    public func setSpotlightElliptical(_ elliptical: Bool) {
        let ids = selection
        perform { document in
            for index in document.annotations.indices where ids.contains(document.annotations[index].id) {
                if case .spotlight(let rect, _) = document.annotations[index].shape {
                    document.annotations[index].shape = .spotlight(rect, elliptical: elliptical)
                }
            }
        }
    }

    /// Moves the visible region without recording an undo step (the overlay selection follows the user's drag).
    public func setViewport(_ rect: CGRect) {
        let bounded = rect.standardized.intersection(document.imageBounds)
        guard !bounded.isNull else { return }
        document.cropRect = bounded
        drawingBounds = bounded
        host?.canvasNeedsDisplay(nil)
    }

    public func setCropRect(_ rect: CGRect) {
        perform { $0.cropRect = rect.standardized.intersection($0.imageBounds) }
    }

    public func setBeautify(_ beautify: BeautifyStyle) {
        perform(coalescingKey: "beautify") { $0.beautify = beautify }
    }

    /// Adds an image layer, scaled to fit within half of the visible area and centered.
    public func addImageLayer(data: Data, image: CGImage, pointScale: CGFloat) {
        let id = UUID()
        var size = CGSize(width: CGFloat(image.width) / pointScale, height: CGFloat(image.height) / pointScale)
        let visible = document.cropRect
        let maxSize = CGSize(width: visible.width * 0.5, height: visible.height * 0.5)
        let factor = min(1, maxSize.width / max(size.width, 1), maxSize.height / max(size.height, 1))
        size = CGSize(width: size.width * factor, height: size.height * factor)
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        let annotation = Annotation(shape: .image(rect, assetID: id), style: AnnotationStyle(shadow: true))
        perform { document in
            document.assets[id] = data
            document.annotations.append(annotation)
        }
        tool = .select
        selection = [annotation.id]
    }

    // MARK: - Pasteboard

    public func copySelection(to pasteboard: NSPasteboard = .general) -> Bool {
        let annotations = selectedAnnotations
        guard !annotations.isEmpty, let data = try? JSONEncoder().encode(annotations) else { return false }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: Self.pasteboardType)
        return true
    }

    public func pasteAnnotations(from pasteboard: NSPasteboard = .general) -> Bool {
        guard let data = pasteboard.data(forType: Self.pasteboardType),
            let annotations = try? JSONDecoder().decode([Annotation].self, from: data), !annotations.isEmpty
        else { return false }
        let copies = annotations.map { annotation -> Annotation in
            var copy = annotation.moved(by: CGPoint(x: 16, y: 16))
            copy.id = UUID()
            return copy
        }
        perform { $0.annotations.append(contentsOf: copies) }
        tool = .select
        selection = Set(copies.map(\.id))
        return true
    }

    // MARK: - Snapping

    private func snap(delta: CGPoint, movingBounds: CGRect, excluding: Set<UUID>) -> (CGPoint, [GuideLine]) {
        guard !movingBounds.isNull else { return (delta, []) }
        let threshold: CGFloat = 5
        let target = movingBounds.offsetBy(dx: delta.x, dy: delta.y)
        let canvas = document.cropRect
        var xCandidates: [CGFloat] = [canvas.minX, canvas.midX, canvas.maxX]
        var yCandidates: [CGFloat] = [canvas.minY, canvas.midY, canvas.maxY]
        for annotation in document.annotations where !excluding.contains(annotation.id) && !annotation.isHidden {
            let bounds = annotation.bounds
            xCandidates += [bounds.minX, bounds.midX, bounds.maxX]
            yCandidates += [bounds.minY, bounds.midY, bounds.maxY]
        }
        var result = delta
        var lines: [GuideLine] = []
        func best(_ values: [CGFloat], _ candidates: [CGFloat]) -> (offset: CGFloat, position: CGFloat)? {
            var found: (CGFloat, CGFloat)?
            for value in values {
                for candidate in candidates {
                    let offset = candidate - value
                    if abs(offset) <= threshold, abs(offset) < abs(found?.0 ?? .infinity) { found = (offset, candidate) }
                }
            }
            return found
        }
        if let x = best([target.minX, target.midX, target.maxX], xCandidates) {
            result.x += x.offset
            lines.append(GuideLine(axis: .vertical, position: x.position))
        }
        if let y = best([target.minY, target.midY, target.maxY], yCandidates) {
            result.y += y.offset
            lines.append(GuideLine(axis: .horizontal, position: y.position))
        }
        return (result, lines)
    }

    // MARK: - Low-level mutation

    private func clamp(_ point: CGPoint) -> CGPoint {
        let bounds = effectiveBounds
        return CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    private func mutateAnnotations(_ body: (inout [Annotation]) -> Void) {
        body(&document.annotations)
    }

    private func replace(id: UUID, with annotation: Annotation) {
        guard let index = document.index(of: id) else { return }
        let old = document.annotations[index].bounds
        document.annotations[index] = annotation
        host?.canvasNeedsDisplay(old.union(annotation.bounds).insetBy(dx: -24, dy: -24))
    }

    private func appendWithoutRecording(_ annotation: Annotation) {
        document.annotations.append(annotation)
        host?.canvasNeedsDisplay(annotation.bounds.insetBy(dx: -24, dy: -24))
    }

    private func removeWithoutRecording(_ id: UUID) {
        document.annotations.removeAll { $0.id == id }
        host?.canvasNeedsDisplay(nil)
    }

    private func commitInteraction() {
        if editingTextID != nil { return }
        if let before = stateBeforeInteraction, before != document.state {
            history.record(before)
            onChange?()
        }
        stateBeforeInteraction = nil
    }
}
