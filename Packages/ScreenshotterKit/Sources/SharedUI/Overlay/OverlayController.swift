import AnnotationKit
import AppKit
import CaptureKit
import ExportKit
import Observation
import SettingsKit
import SwiftUI

/// What the overlay is used for.
public enum OverlayMode: Equatable, Sendable {
    /// Select an area, annotate it in place and act on it.
    case annotate
    /// Select an area and return it immediately (text recognition, scrolling capture).
    case pickRegion(purpose: RegionPurpose)
    /// Click a window to capture it.
    case pickWindow
}

public enum RegionPurpose: Equatable, Sendable {
    case recognizeText
    case scrolling
    /// Pick what to record: drag an area, click a highlighted window, or click anywhere for the whole display.
    case recording
}

/// Actions available from the overlay.
public enum OverlayAction: Equatable, Sendable {
    case copy
    case save
    case saveAs
    case copyAndSave
    case openEditor
    case pin
    case recognizeText
}

public enum OverlayResult {
    case cancelled
    case finished(document: AnnotationDocument, action: OverlayAction, region: SavedRegion)
    case region(snapshot: DisplaySnapshot, rect: CGRect)
    case window(WindowInfo)
}

/// Runs the full-screen capture overlay across all displays.
@MainActor
public final class OverlayController {
    enum Phase: Equatable {
        case hovering
        case selecting(start: CGPoint)
        case selected
        case adjusting(handle: HandleKind, original: CGRect)
        case moving(start: CGPoint, original: CGRect)
        case forwarding
    }

    /// The current mode; Space switches between area and window capture while hovering.
    public private(set) var mode: OverlayMode
    let settings: AppSettings
    let renderer = AnnotationRenderer()
    lazy var colorPasteboard: NSPasteboard = .general
    let snapshots: [DisplaySnapshot]
    let windows: [WindowInfo]
    private let completion: (OverlayResult) -> Void

    private var overlayWindows: [OverlayWindow] = []
    private(set) var phase: Phase = .hovering
    private(set) var activeDisplayID: CGDirectDisplayID?
    private(set) var selection: CGRect = .zero
    private(set) var model: AnnotationEditorModel?
    private(set) var windowSnappingActive: Bool
    private var spaceHeld = false
    private var lastDragPoint: CGPoint?
    private var pendingWindowPick: WindowInfo?
    private var finished = false
    private var previousApplication: NSRunningApplication?
    private var localMonitor: Any?

    public init(
        snapshots: [DisplaySnapshot],
        windows: [WindowInfo],
        mode: OverlayMode,
        settings: AppSettings = .shared,
        completion: @escaping (OverlayResult) -> Void
    ) {
        self.snapshots = snapshots
        self.windows = windows
        self.mode = mode
        self.settings = settings
        self.completion = completion
        self.windowSnappingActive = mode == .pickWindow || mode == .pickRegion(purpose: .recording) || settings.highlightWindowsInAreaMode
    }

    // MARK: - Lifecycle

    public func show() {
        previousApplication = NSWorkspace.shared.frontmostApplication
        if previousApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier { previousApplication = nil }
        prepareWindows()
        let mouseScreenID = NSScreen.underMouse?.displayID
        for window in overlayWindows {
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        let keyWindow = overlayWindows.first { $0.snapshot.displayID == mouseScreenID } ?? overlayWindows.first
        keyWindow?.makeKeyAndOrderFront(nil)
        keyWindow?.makeFirstResponder(keyWindow?.overlayView)
        NSCursor.crosshair.set()
        for window in overlayWindows {
            window.overlayView.refreshHover(at: NSEvent.mouseLocation)
        }
    }

    /// Creates one overlay window per display without putting them on screen.
    func prepareWindows() {
        guard overlayWindows.isEmpty else { return }
        for snapshot in snapshots {
            overlayWindows.append(OverlayWindow(snapshot: snapshot, controller: self))
        }
    }

    /// Closes the overlay without producing a result.
    public func cancel() {
        finish(.cancelled)
    }

    private func finish(_ result: OverlayResult) {
        guard !finished else { return }
        finished = true
        model?.endTextEditing()
        ColorPanelCoordinator.shared.dismiss()
        for window in overlayWindows {
            window.overlayView.tearDown()
            window.orderOut(nil)
        }
        overlayWindows.removeAll()
        NSCursor.arrow.set()
        let restoreFocus: Bool
        switch result {
        case .finished(_, let action, _): restoreFocus = action != .openEditor && action != .saveAs
        case .cancelled, .region, .window: restoreFocus = true
        }
        // Give focus back to the app the user was in (scrolling capture relies on this so scroll events reach it).
        if restoreFocus { previousApplication?.activate() }
        // Deliver after the current event has been fully handled: the receiver typically releases this controller,
        // and views may still be finishing the mouse or key event that ended the overlay.
        let completion = self.completion
        DispatchQueue.main.async { completion(result) }
    }

    // MARK: - Snapshot helpers

    func snapshot(for displayID: CGDirectDisplayID) -> DisplaySnapshot? {
        snapshots.first { $0.displayID == displayID }
    }

    func view(for displayID: CGDirectDisplayID) -> OverlayView? {
        overlayWindows.first { $0.snapshot.displayID == displayID }?.overlayView
    }

    /// The window under `localPoint` of a display, converted to that display's local coordinates.
    func hoveredWindow(at localPoint: CGPoint, on snapshot: DisplaySnapshot) -> (info: WindowInfo, rect: CGRect)? {
        guard windowSnappingActive, phase == .hovering else { return nil }
        let global = CGPoint(x: snapshot.frame.minX + localPoint.x, y: snapshot.frame.maxY - localPoint.y)
        guard let window = WindowList.window(at: global, in: windows) else { return nil }
        let local = ScreenGeometry.localRect(fromAppKit: window.frame, screenFrame: snapshot.frame)
        let clipped = local.intersection(CGRect(origin: .zero, size: snapshot.pointSize))
        guard !clipped.isNull, clipped.width > 4, clipped.height > 4 else { return nil }
        return (window, clipped)
    }

    // MARK: - Mouse

    func mouseDown(_ event: NSEvent, at point: CGPoint, in view: OverlayView) {
        let displayID = view.snapshot.displayID
        switch phase {
        case .hovering where mode == .pickWindow:
            // Pick the window under the pointer at mouse-down; a slight movement while clicking must not cancel it.
            pendingWindowPick = hoveredWindow(at: point, on: view.snapshot)?.info
            if pendingWindowPick == nil { view.flashMessage(L("No window under the pointer")) }
        case .hovering:
            activeDisplayID = displayID
            phase = .selecting(start: point)
            selection = CGRect(origin: point, size: .zero)
            lastDragPoint = point
            updateAllViews()
        case .selected:
            guard displayID == activeDisplayID else { return }
            if let canvas = view.canvasView, let model {
                let tolerance: CGFloat = 4
                let annotationHandle = model.handle(at: point, tolerance: tolerance)
                if annotationHandle == nil, let handle = selectionHandle(at: point) {
                    phase = .adjusting(handle: handle, original: selection)
                    return
                }
                let inside = selection.insetBy(dx: -2, dy: -2).contains(point)
                if annotationHandle != nil || (inside && !shouldMoveSelection(at: point, event: event)) {
                    phase = .forwarding
                    canvas.handleMouseDown(event)
                    return
                }
                if inside {
                    phase = .moving(start: point, original: selection)
                    NSCursor.closedHand.set()
                    return
                }
                if !model.hasAnnotations {
                    // Start over with a new selection.
                    removeAnnotationUI()
                    phase = .selecting(start: point)
                    selection = CGRect(origin: point, size: .zero)
                    updateAllViews()
                }
            } else if let handle = selectionHandle(at: point) {
                phase = .adjusting(handle: handle, original: selection)
            } else if selection.contains(point) {
                phase = .moving(start: point, original: selection)
            } else {
                phase = .selecting(start: point)
                selection = CGRect(origin: point, size: .zero)
                updateAllViews()
            }
        default:
            break
        }
    }

    func mouseDragged(_ event: NSEvent, at rawPoint: CGPoint, in view: OverlayView) {
        guard view.snapshot.displayID == activeDisplayID else { return }
        let bounds = CGRect(origin: .zero, size: view.snapshot.pointSize)
        let point = CGPoint(x: min(max(rawPoint.x, 0), bounds.width), y: min(max(rawPoint.y, 0), bounds.height))
        switch phase {
        case .selecting(let start):
            defer { lastDragPoint = point }
            if spaceHeld, let last = lastDragPoint {
                // Space-drag repositions the selection while drawing it.
                let moved = selection.offsetBy(dx: point.x - last.x, dy: point.y - last.y).clampedInside(bounds)
                let delta = CGPoint(x: moved.minX - selection.minX, y: moved.minY - selection.minY)
                selection = moved
                phase = .selecting(start: start + delta)
            } else {
                var end = point
                if event.modifierFlags.contains(.shift) { end = Geometry.squareCorner(anchor: start, point: end) }
                if event.modifierFlags.contains(.option) {
                    let delta = end - start
                    selection = CGRect(corner: start - delta, corner: end).intersection(bounds)
                } else {
                    selection = CGRect(corner: start, corner: end).intersection(bounds)
                }
            }
            updateAllViews()
        case .adjusting(let handle, let original):
            var rect = original.resizing(handle: handle, to: point, keepAspect: event.modifierFlags.contains(.shift))
            rect = rect.intersection(bounds)
            if !rect.isNull, rect.width >= 1, rect.height >= 1 {
                selection = rect
                model?.setViewport(selection)
                updateAllViews()
            }
        case .moving(let start, let original):
            let delta = point - start
            // Annotations stay attached to the screen content; only the visible region moves.
            selection = original.offsetBy(dx: delta.x, dy: delta.y).clampedInside(bounds)
            model?.setViewport(selection)
            updateAllViews()
        case .forwarding:
            view.canvasView?.handleMouseDragged(event)
        default:
            break
        }
    }

    func mouseUp(_ event: NSEvent, at point: CGPoint, in view: OverlayView) {
        if mode == .pickWindow, phase == .hovering {
            if let window = pendingWindowPick {
                pendingWindowPick = nil
                finish(.window(window))
            }
            return
        }
        switch phase {
        case .selecting:
            guard view.snapshot.displayID == activeDisplayID else { return }
            if selection.width < 3 || selection.height < 3 {
                handleClick(at: point, in: view)
            } else {
                selection = selection.pixelAligned(scale: view.snapshot.scale)
                selectionCompleted(in: view)
            }
        case .adjusting, .moving:
            selection = selection.pixelAligned(scale: view.snapshot.scale)
            model?.setViewport(selection)
            phase = .selected
            updateAllViews()
        case .forwarding:
            view.canvasView?.handleMouseUp(event)
            phase = .selected
            updateAllViews()
        default:
            break
        }
    }

    func mouseMoved(at point: CGPoint, in view: OverlayView) {
        for other in overlayWindows.map(\.overlayView) where other !== view {
            other.clearHover()
        }
        view.updateHover(at: point)
    }

    func rightMouseDown(at point: CGPoint, in view: OverlayView) {
        if case .selected = phase, let canvas = view.canvasView, selection.contains(point), model?.hitTest(point, tolerance: 4) != nil {
            if let event = NSApp.currentEvent { canvas.rightMouseDown(with: event) }
            return
        }
        cancel()
    }

    private func shouldMoveSelection(at point: CGPoint, event: NSEvent) -> Bool {
        guard let model else { return true }
        if spaceHeld { return true }
        return model.tool == .select && model.hitTest(point, tolerance: 4) == nil && !model.hasAnnotations
    }

    private func handleClick(at point: CGPoint, in view: OverlayView) {
        let snapshot = view.snapshot
        let bounds = CGRect(origin: .zero, size: snapshot.pointSize)
        if mode == .pickWindow {
            if let hovered = hoveredWindowForClick(at: point, on: snapshot) {
                finish(.window(hovered.info))
            } else {
                phase = .hovering
                updateAllViews()
            }
            return
        }
        if windowSnappingActive, let hovered = hoveredWindowForClick(at: point, on: snapshot) {
            if mode == .pickRegion(purpose: .recording) {
                // Recording a window follows it wherever it moves, so return the window itself rather than its area.
                finish(.window(hovered.info))
                return
            }
            selection = hovered.rect.pixelAligned(scale: snapshot.scale)
        } else {
            selection = bounds
        }
        selectionCompleted(in: view)
    }

    private func hoveredWindowForClick(at point: CGPoint, on snapshot: DisplaySnapshot) -> (info: WindowInfo, rect: CGRect)? {
        let saved = phase
        phase = .hovering
        defer { phase = saved }
        return hoveredWindow(at: point, on: snapshot)
    }

    private func selectionCompleted(in view: OverlayView) {
        switch mode {
        case .pickRegion:
            finish(.region(snapshot: view.snapshot, rect: selection))
        case .pickWindow:
            phase = .hovering
        case .annotate:
            phase = .selected
            installAnnotationUI(in: view)
            updateAllViews()
        }
    }

    // MARK: - Annotation UI

    private func installAnnotationUI(in view: OverlayView) {
        if model == nil {
            var document = AnnotationDocument(baseImage: view.snapshot.image, scale: view.snapshot.scale, cropRect: selection)
            document.sourceApplication = previousApplication?.localizedName
            let model = AnnotationEditorModel(document: document, settings: settings)
            model.drawingBounds = selection
            model.snappingEnabled = true
            model.onChange = { [weak self] in
                guard let self, let model = self.model else { return }
                if model.document.cropRect != self.selection { model.setViewport(self.selection) }
            }
            self.model = model
        }
        guard let model else { return }
        view.installAnnotationUI(model: model, actions: actionGroups())
    }

    private func removeAnnotationUI() {
        for window in overlayWindows { window.overlayView.removeAnnotationUI() }
        model = nil
    }

    func actionGroups() -> [[ToolbarAction]] {
        let canUndo = model?.canUndo ?? false
        let canRedo = model?.canRedo ?? false
        return [
            [
                ToolbarAction(id: "undo", symbol: "arrow.uturn.backward", title: L("Undo (⌘Z)"), isEnabled: canUndo) { [weak self] in self?.model?.undo() },
                ToolbarAction(id: "redo", symbol: "arrow.uturn.forward", title: L("Redo (⇧⌘Z)"), isEnabled: canRedo) { [weak self] in self?.model?.redo() },
            ],
            [
                ToolbarAction(id: "ocr", symbol: "text.viewfinder", title: L("Copy Text (⌘T)")) { [weak self] in self?.perform(.recognizeText) },
                ToolbarAction(id: "pin", symbol: "pin", title: L("Pin to Screen (⌘P)")) { [weak self] in self?.perform(.pin) },
                ToolbarAction(id: "editor", symbol: "slider.horizontal.below.square.and.square.filled", title: L("Open in Editor (⌘E)")) { [weak self] in
                    self?.perform(.openEditor)
                },
            ],
            [
                ToolbarAction(id: "save", symbol: "square.and.arrow.down", title: L("Save (⌘S)")) { [weak self] in self?.perform(.save) },
                ToolbarAction(id: "copy", symbol: "doc.on.doc", title: L("Copy (⌘C)")) { [weak self] in self?.perform(.copy) },
            ],
            [
                ToolbarAction(id: "close", symbol: "xmark", title: L("Close (Esc)")) { [weak self] in self?.cancel() }
            ],
        ]
    }

    /// Finishes with `action` using the current selection.
    func perform(_ action: OverlayAction) {
        guard let displayID = activeDisplayID, let snapshot = snapshot(for: displayID), selection.width >= 1, selection.height >= 1 else { return }
        model?.endTextEditing()
        var document: AnnotationDocument
        if let model {
            document = model.document
            document.cropRect = selection
        } else {
            document = AnnotationDocument(baseImage: snapshot.image, scale: snapshot.scale, cropRect: selection)
            document.sourceApplication = previousApplication?.localizedName
        }
        let region = SavedRegion(displayID: displayID, rect: selection)
        finish(.finished(document: document, action: action, region: region))
    }

    private func performEnterAction() {
        switch settings.overlayEnterAction {
        case .copy: perform(.copy)
        case .save: perform(.save)
        case .copyAndSave: perform(.copyAndSave)
        case .openEditor: perform(.openEditor)
        case .pin: perform(.pin)
        }
    }

    // MARK: - Keyboard

    func keyDown(_ event: NSEvent, in view: OverlayView) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 49, !flags.contains(.command) {  // space
            if phase == .hovering {
                switch mode {
                case .annotate:
                    mode = .pickWindow
                    windowSnappingActive = true
                case .pickWindow:
                    mode = .annotate
                    windowSnappingActive = false
                case .pickRegion:
                    windowSnappingActive.toggle()
                }
                for window in overlayWindows {
                    window.overlayView.showHint()
                    window.overlayView.refreshHover(at: NSEvent.mouseLocation)
                }
                updateAllViews()
            } else {
                spaceHeld = true
            }
            return
        }

        if case .selected = phase, let canvas = activeCanvas, canvas.handleKeyDown(event) {
            updateAllViews()
            return
        }
        handleOverlayKey(event, flags: flags, characters: characters, in: view)
    }

    func keyUp(_ event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
    }

    private var activeCanvas: AnnotationCanvasView? {
        activeDisplayID.flatMap { view(for: $0)?.canvasView }
    }

    /// Overlay-level shortcuts (also reached when the canvas does not consume a key).
    @discardableResult
    func handleOverlayKey(_ event: NSEvent, flags: NSEvent.ModifierFlags, characters: String, in view: OverlayView?) -> Bool {
        let isSelected = phase == .selected
        if flags.contains(.command) {
            switch characters {
            case "c" where isSelected: perform(.copy)
            case "s" where isSelected: perform(flags.contains(.shift) ? .saveAs : .save)
            case "e" where isSelected: perform(.openEditor)
            case "p" where isSelected: perform(.pin)
            case "t" where isSelected: perform(.recognizeText)
            case "w", ".": cancel()
            default: return false
            }
            return true
        }
        switch event.keyCode {
        case 53:  // escape
            cancel()
            return true
        case 36, 76:  // return
            if isSelected {
                performEnterAction()
            } else if phase == .hovering, let view {
                // Return while hovering captures the whole screen under the pointer.
                activeDisplayID = view.snapshot.displayID
                selection = CGRect(origin: .zero, size: view.snapshot.pointSize)
                selectionCompleted(in: view)
            }
            return true
        case 123, 124, 125, 126:  // arrows move or resize the selection
            guard isSelected, let displayID = activeDisplayID, let snapshot = snapshot(for: displayID) else { return false }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1 / snapshot.scale
            let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
            let dy: CGFloat = event.keyCode == 126 ? -step : (event.keyCode == 125 ? step : 0)
            let bounds = CGRect(origin: .zero, size: snapshot.pointSize)
            if flags.contains(.option) {
                let resized = CGRect(x: selection.minX, y: selection.minY, width: max(1, selection.width + dx), height: max(1, selection.height + dy))
                selection = resized.intersection(bounds)
            } else {
                selection = selection.offsetBy(dx: dx, dy: dy).clampedInside(bounds)
            }
            model?.setViewport(selection)
            updateAllViews()
            return true
        default:
            break
        }
        if characters == "c", phase == .hovering || { if case .selecting = phase { return true } else { return false } }(), let view,
            let color = view.hoverColor
        {
            let value = flags.contains(.shift) ? color.rgbString : color.hexString
            if PasteboardWriter.write(text: value, pasteboard: colorPasteboard) {
                view.flashMessage(LF("Copied %@", value))
            }
            return true
        }
        if characters == "f", phase == .hovering, let view, mode == .annotate {
            activeDisplayID = view.snapshot.displayID
            selection = CGRect(origin: .zero, size: view.snapshot.pointSize)
            selectionCompleted(in: view)
            return true
        }
        return false
    }

    // MARK: - Selection handles

    func selectionHandle(at point: CGPoint) -> HandleKind? {
        guard selection.width > 0 else { return nil }
        let radius: CGFloat = 7
        return HandleKind.rectHandles.first { selection.point(for: $0).distance(to: point) <= radius }
    }

    // MARK: - View updates

    func updateAllViews() {
        for window in overlayWindows {
            window.overlayView.update()
        }
    }
}

/// Borderless window covering one display.
@MainActor
final class OverlayWindow: NSPanel {
    let snapshot: DisplaySnapshot
    let overlayView: OverlayView

    init(snapshot: DisplaySnapshot, controller: OverlayController) {
        self.snapshot = snapshot
        overlayView = OverlayView(snapshot: snapshot, controller: controller)
        super.init(contentRect: snapshot.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = WindowLevels.overlay
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlayView
        setFrame(snapshot.frame, display: false)
        setAccessibilityLabel(L("Screenshot overlay"))
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
