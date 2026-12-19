import AnnotationKit
import AppKit
import CaptureKit
import Observation
import SettingsKit
import SwiftUI

/// The content of one overlay window: frozen screen image, dimming, selection chrome, loupe and toolbars.
@MainActor
final class OverlayView: NSView {
    let snapshot: DisplaySnapshot
    /// Weak so a view that is still finishing an event never touches a controller that has already been released.
    private weak var controllerRef: OverlayController?

    private(set) var canvasView: AnnotationCanvasView?
    private let imageLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handlesLayer = CAShapeLayer()
    private let windowHighlightLayer = CAShapeLayer()
    private let guidesLayer = CAShapeLayer()
    private let loupe = LoupeView(frame: CGRect(origin: .zero, size: LoupeView.size))
    private let sizeLabel = PillLabel()
    private let windowLabel = PillLabel()
    private let hintLabel = PillLabel()
    private let messageLabel = PillLabel()

    private var toolHost: NSHostingView<ToolPaletteView>?
    private var styleHost: NSHostingView<StyleBarView>?
    private var actionHost: NSHostingView<ActionBarView>?
    private var trackingArea: NSTrackingArea?
    private var hoverPoint: CGPoint?
    private var hoveredWindowRect: CGRect?
    private var messageWorkItem: DispatchWorkItem?
    private var hintFadeWorkItem: DispatchWorkItem?

    init(snapshot: DisplaySnapshot, controller: OverlayController) {
        self.snapshot = snapshot
        controllerRef = controller
        super.init(frame: CGRect(origin: .zero, size: snapshot.pointSize))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        layer = root

        imageLayer.contents = snapshot.image
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest
        imageLayer.frame = bounds
        root.addSublayer(imageLayer)

        let dim = CGFloat(controller.settings.dimOpacity)
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(dim).cgColor
        dimLayer.frame = bounds
        root.addSublayer(dimLayer)

        windowHighlightLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        windowHighlightLayer.strokeColor = NSColor.controlAccentColor.cgColor
        windowHighlightLayer.lineWidth = 2
        root.addSublayer(windowHighlightLayer)

        guidesLayer.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        guidesLayer.lineWidth = 1
        guidesLayer.lineDashPattern = [4, 3]
        guidesLayer.shadowColor = NSColor.black.cgColor
        guidesLayer.shadowOpacity = 0.6
        guidesLayer.shadowRadius = 1
        guidesLayer.shadowOffset = .zero
        root.addSublayer(guidesLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.white.cgColor
        borderLayer.lineWidth = 1
        borderLayer.shadowColor = NSColor.black.cgColor
        borderLayer.shadowOpacity = 0.5
        borderLayer.shadowRadius = 2
        borderLayer.shadowOffset = .zero
        root.addSublayer(borderLayer)

        handlesLayer.fillColor = NSColor.white.cgColor
        handlesLayer.strokeColor = NSColor.controlAccentColor.cgColor
        handlesLayer.lineWidth = 1.5
        handlesLayer.shadowColor = NSColor.black.cgColor
        handlesLayer.shadowOpacity = 0.35
        handlesLayer.shadowRadius = 2
        handlesLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        root.addSublayer(handlesLayer)

        for label in [sizeLabel, windowLabel, hintLabel, messageLabel] {
            label.isHidden = true
            addSubview(label)
        }
        loupe.isHidden = true
        addSubview(loupe)

        showHint()
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func tearDown() {
        canvasView?.model.host = nil
        messageWorkItem?.cancel()
        hintFadeWorkItem?.cancel()
    }

    // MARK: - Hint

    /// Shows the hint for the current mode, fading it out after a few seconds.
    func showHint() {
        guard let controller = controllerRef else { return }
        let text: String
        switch controller.mode {
        case .annotate: text = L("Drag to select an area · Space: capture a window · Esc: cancel")
        case .pickRegion(.recognizeText): text = L("Select the text to recognize · Esc: cancel")
        case .pickRegion(.scrolling): text = L("Select the area that scrolls · Esc: cancel")
        case .pickRegion(.recording):
            text =
                controller.windowSnappingActive
                ? L("Drag to record an area · Click a window to record it · Space: whole screen · Esc: cancel")
                : L("Drag to record an area · Click to record the whole screen · Space: windows · Esc: cancel")
        case .pickWindow: text = L("Click a window to capture it · Space: select an area · Esc: cancel")
        }
        let showsColorHint = controller.settings.showMagnifier && controller.mode != .pickRegion(purpose: .recording)
        hintLabel.text = showsColorHint ? LF("%@ · Copy color with C (HEX) or ⇧C (RGB)", text) : text
        hintLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let size = hintLabel.fittingSize
        hintLabel.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - 60, width: size.width, height: size.height)
        hintLabel.alphaValue = 1
        hintLabel.isHidden = NSScreen.underMouse?.displayID != snapshot.displayID
        hintFadeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.4
                self.hintLabel.animator().alphaValue = 0
            }
        }
        hintFadeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    // MARK: - Annotation UI

    func installAnnotationUI(model: AnnotationEditorModel, actions: [[ToolbarAction]]) {
        guard let controller = controllerRef else { return }
        removeAnnotationUI()
        let canvas = AnnotationCanvasView(model: model, renderer: controller.renderer, mode: .overlay)
        canvas.frame = bounds
        canvas.handlesCommandKeys = true
        canvas.forwardsMouseToSuperview = true
        canvas.unhandledKeyDown = { [weak self] event in
            guard let self, let controller = self.controllerRef else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            return controller.handleOverlayKey(event, flags: flags, characters: event.charactersIgnoringModifiers?.lowercased() ?? "", in: self)
        }
        addSubview(canvas, positioned: .below, relativeTo: loupe)
        canvasView = canvas

        let size = controller.settings.toolbarSize
        let tools = NSHostingView(rootView: ToolPaletteView(model: model, axis: .vertical))
        let style = NSHostingView(rootView: StyleBarView(model: model))
        let actionBar = NSHostingView(rootView: ActionBarView(groups: actions, size: size))
        for host in [tools, style, actionBar] as [NSView] {
            addSubview(host)
        }
        toolHost = tools
        styleHost = style
        actionHost = actionBar
        observeModel(model)
        layoutToolbars()
        window?.makeFirstResponder(self)
    }

    func removeAnnotationUI() {
        canvasView?.removeFromSuperview()
        canvasView = nil
        toolHost?.removeFromSuperview()
        styleHost?.removeFromSuperview()
        actionHost?.removeFromSuperview()
        toolHost = nil
        styleHost = nil
        actionHost = nil
    }

    private func observeModel(_ model: AnnotationEditorModel) {
        withObservationTracking {
            _ = model.tool
            _ = model.selection
            _ = model.displayedCapabilities
            _ = model.canUndo
            _ = model.canRedo
            _ = model.settings.values.toolbar
            _ = model.settings.values.palette
        } onChange: { [weak self, weak model] in
            DispatchQueue.main.async {
                guard let self, let model, let controller = self.controllerRef, self.canvasView?.model === model else { return }
                self.actionHost?.rootView = ActionBarView(groups: controller.actionGroups(), size: controller.settings.toolbarSize)
                self.layoutToolbars()
                self.observeModel(model)
            }
        }
    }

    // MARK: - Layout

    private var isActive: Bool { controllerRef?.activeDisplayID == snapshot.displayID }

    func update() {
        guard let controller = controllerRef else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let selection = controller.selection
        let hasSelection = isActive && selection.width >= 1 && selection.height >= 1
        let phase = controller.phase

        // Dimming with a hole for the selection.
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)
        if hasSelection { dimPath.addRect(selection) }
        if case .hovering = phase, let windowRect = hoveredWindowRect {
            dimPath.addRect(windowRect)
        }
        dimLayer.path = dimPath

        borderLayer.path = hasSelection ? CGPath(rect: selection.insetBy(dx: -0.5, dy: -0.5), transform: nil) : nil

        let showsHandles = hasSelection && controller.mode == .annotate && phase != .hovering && !isSelecting(phase)
        if showsHandles {
            let handles = CGMutablePath()
            for handle in HandleKind.rectHandles {
                let point = selection.point(for: handle)
                handles.addEllipse(in: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
            }
            handlesLayer.path = handles
        } else {
            handlesLayer.path = nil
        }

        if case .hovering = phase, let windowRect = hoveredWindowRect {
            windowHighlightLayer.path = CGPath(rect: windowRect.insetBy(dx: 1, dy: 1), transform: nil)
        } else {
            windowHighlightLayer.path = nil
        }
        windowLabel.isHidden = !(phase == .hovering && hoveredWindowRect != nil)

        // Size label.
        if hasSelection {
            let width = Int((selection.width * snapshot.scale).rounded())
            let height = Int((selection.height * snapshot.scale).rounded())
            sizeLabel.text = "\(width) × \(height)"
            sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let size = sizeLabel.fittingSize
            var origin = CGPoint(x: selection.minX, y: selection.minY - size.height - 6)
            if origin.y < 4 { origin.y = selection.minY + 6; origin.x = selection.minX + 6 }
            origin.x = min(max(origin.x, 4), bounds.width - size.width - 4)
            sizeLabel.frame = CGRect(origin: origin, size: size)
            sizeLabel.isHidden = false
        } else {
            sizeLabel.isHidden = true
        }

        if phase != .hovering { hintLabel.isHidden = true }
        updateGuides()
        updateLoupeVisibility()
        if toolHost != nil { layoutToolbars() }
        canvasView?.needsDisplay = true
        if let canvas = canvasView {
            canvas.isHidden = !isActive
        }
    }

    private func isSelecting(_ phase: OverlayController.Phase) -> Bool {
        if case .selecting = phase { return true }
        return false
    }

    private func layoutToolbars() {
        guard let controller = controllerRef else { return }
        guard let toolHost, let styleHost, let actionHost, isActive else {
            toolHost?.isHidden = true
            styleHost?.isHidden = true
            actionHost?.isHidden = true
            return
        }
        let interacting = controller.phase != .selected && controller.phase != .forwarding
        for host in [toolHost, styleHost, actionHost] as [NSView] { host.isHidden = interacting }
        guard !interacting else { return }

        let selection = controller.selection
        let margin: CGFloat = 8
        let screen = bounds.insetBy(dx: margin, dy: margin)

        // Tools: right of the selection, else left, else inside.
        let toolSize = toolHost.fittingSize
        var toolOrigin = CGPoint(x: selection.maxX + margin, y: selection.minY)
        if toolOrigin.x + toolSize.width > screen.maxX {
            toolOrigin.x = selection.minX - margin - toolSize.width
            if toolOrigin.x < screen.minX { toolOrigin.x = selection.maxX - toolSize.width - margin }
        }
        toolOrigin.y = min(max(toolOrigin.y, screen.minY), screen.maxY - toolSize.height)
        toolHost.frame = CGRect(origin: toolOrigin, size: toolSize).integral

        // Actions: below the selection (right aligned), else above, else inside.
        let actionSize = actionHost.fittingSize
        var below = true
        var actionOrigin = CGPoint(x: selection.maxX - actionSize.width, y: selection.maxY + margin)
        if actionOrigin.y + actionSize.height > screen.maxY {
            below = false
            actionOrigin.y = selection.minY - margin - actionSize.height
            if actionOrigin.y < screen.minY {
                actionOrigin.y = selection.maxY - actionSize.height - margin
                below = true
            }
        }
        actionOrigin.x = min(max(actionOrigin.x, screen.minX), screen.maxX - actionSize.width)
        let actionFrame = CGRect(origin: actionOrigin, size: actionSize).integral
        actionHost.frame = actionFrame

        // Style bar: same row as the actions, left aligned; moves to the opposite side when it would overlap.
        let styleSize = styleHost.fittingSize
        var styleOrigin = CGPoint(x: selection.minX, y: actionFrame.minY)
        styleOrigin.x = min(max(styleOrigin.x, screen.minX), screen.maxX - styleSize.width)
        var styleFrame = CGRect(origin: styleOrigin, size: styleSize)
        if styleFrame.intersects(actionFrame.insetBy(dx: -margin / 2, dy: 0)) {
            styleFrame.origin.y =
                below
                ? min(actionFrame.maxY + margin / 2, screen.maxY - styleSize.height)
                : max(actionFrame.minY - margin / 2 - styleSize.height, screen.minY)
            if styleFrame.intersects(actionFrame) {
                styleFrame.origin.y = below ? selection.minY - margin - styleSize.height : selection.maxY + margin
            }
        }
        if styleFrame.intersects(toolHost.frame) {
            styleFrame.origin.x = max(screen.minX, toolHost.frame.minX - margin - styleSize.width)
        }
        styleHost.frame = styleFrame.integral
        styleHost.isHidden = styleSize.width < 30 || model?.displayedCapabilities.isEmpty == true

        // Keep the size label readable: move it inside the selection when a toolbar covers it.
        let toolbarFrames = [toolHost.frame, actionFrame, styleHost.isHidden ? .zero : styleHost.frame]
        if toolbarFrames.contains(where: { $0.intersects(sizeLabel.frame) }) {
            sizeLabel.frame.origin = CGPoint(x: selection.minX + 6, y: selection.minY + 6)
        }
    }

    private var model: AnnotationEditorModel? { canvasView?.model }

    // MARK: - Hover, loupe and guides

    func refreshHover(at globalPoint: CGPoint) {
        guard NSMouseInRect(globalPoint, snapshot.frame, false) else {
            clearHover()
            return
        }
        updateHover(at: ScreenGeometry.localPoint(fromAppKit: globalPoint, screenFrame: snapshot.frame))
    }

    func updateHover(at point: CGPoint) {
        guard let controller = controllerRef else { return }
        hoverPoint = point
        if let hovered = controller.hoveredWindow(at: point, on: snapshot) {
            hoveredWindowRect = hovered.rect
            windowLabel.text = hovered.info.displayName
            windowLabel.font = .systemFont(ofSize: 11, weight: .semibold)
            let size = windowLabel.fittingSize
            let width = min(size.width, max(60, hovered.rect.width - 12))
            windowLabel.frame = CGRect(x: hovered.rect.minX + 6, y: hovered.rect.minY + 6, width: width, height: size.height)
        } else {
            hoveredWindowRect = nil
        }
        if controller.phase == .hovering {
            hintLabel.isHidden = false
        }
        update()
        updateLoupe(at: point)
    }

    func clearHover() {
        hoverPoint = nil
        hoveredWindowRect = nil
        hintLabel.isHidden = true
        update()
    }

    private var showsLoupe: Bool {
        guard let controller = controllerRef, controller.settings.showMagnifier, hoverPoint != nil else { return false }
        switch controller.phase {
        case .hovering: return true
        case .selecting, .adjusting: return isActive || controller.phase == .hovering
        default: return false
        }
    }

    private func updateLoupeVisibility() {
        loupe.isHidden = !showsLoupe
    }

    private func updateLoupe(at point: CGPoint) {
        guard showsLoupe else {
            loupe.isHidden = true
            return
        }
        let pixel = CGPoint(x: point.x * snapshot.scale, y: point.y * snapshot.scale)
        loupe.update(image: snapshot.image, pixel: pixel, pointLocation: point)
        let size = LoupeView.size
        var origin = CGPoint(x: point.x + 22, y: point.y + 22)
        if origin.x + size.width > bounds.width - 4 { origin.x = point.x - 22 - size.width }
        if origin.y + size.height > bounds.height - 4 { origin.y = point.y - 22 - size.height }
        loupe.frame = CGRect(origin: origin, size: size)
        loupe.isHidden = false
    }

    var hoverColor: SampledColor? { loupe.isHidden ? nil : loupe.color }

    private func updateGuides() {
        guard let controller = controllerRef else { return }
        guard controller.settings.showCrosshairGuides, let point = hoverPoint, showsLoupe else {
            guidesLayer.path = nil
            return
        }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: point.x, y: 0)); path.addLine(to: CGPoint(x: point.x, y: bounds.height))
        path.move(to: CGPoint(x: 0, y: point.y)); path.addLine(to: CGPoint(x: bounds.width, y: point.y))
        guidesLayer.path = path
    }

    /// Briefly shows a message in the center of the screen.
    func flashMessage(_ text: String) {
        messageLabel.text = text
        messageLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let size = messageLabel.fittingSize
        messageLabel.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        messageLabel.alphaValue = 1
        messageLabel.isHidden = false
        messageWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.messageLabel.isHidden = true }
        messageWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    // MARK: - Events

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    private func localPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        window?.makeKey()
        controller.mouseDown(event, at: localPoint(event), in: self)
        updateCursor(at: localPoint(event))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        let point = localPoint(event)
        controller.mouseDragged(event, at: point, in: self)
        hoverPoint = point
        if showsLoupe { updateLoupe(at: point) }
        updateGuides()
    }

    override func mouseUp(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        controller.mouseUp(event, at: localPoint(event), in: self)
        updateCursor(at: localPoint(event))
    }

    override func mouseMoved(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        let point = localPoint(event)
        controller.mouseMoved(at: point, in: self)
        updateCursor(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: localPoint(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        controller.rightMouseDown(at: localPoint(event), in: self)
    }

    override func keyDown(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        controller.keyDown(event, in: self)
    }

    override func keyUp(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        controller.keyUp(event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
    }

    private func updateCursor(at point: CGPoint) {
        guard let controller = controllerRef else { return }
        switch controller.phase {
        case .hovering, .selecting:
            NSCursor.crosshair.set()
        case .moving:
            NSCursor.closedHand.set()
        case .adjusting(let handle, _):
            AnnotationEditorModel.cursor(for: handle).set()
        case .forwarding:
            break
        case .selected:
            guard isActive else {
                NSCursor.arrow.set()
                return
            }
            if let model, model.handle(at: point, tolerance: 4) != nil {
                canvasView?.model.cursor(at: point, tolerance: 4).set()
            } else if let handle = controller.selectionHandle(at: point) {
                AnnotationEditorModel.cursor(for: handle).set()
            } else if controller.selection.contains(point), let model {
                if model.tool == .select, model.hitTest(point, tolerance: 4) == nil, !model.hasAnnotations {
                    NSCursor.openHand.set()
                } else {
                    model.cursor(at: point, tolerance: 4).set()
                }
            } else {
                NSCursor.arrow.set()
            }
        }
    }
}

/// A small rounded label with a dark translucent background.
@MainActor
final class PillLabel: NSView {
    private let field = NSTextField(labelWithString: "")

    var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    var font: NSFont? {
        get { field.font }
        set { field.font = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.82).cgColor
        layer?.cornerRadius = 6
        layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        layer?.borderWidth = 0.5
        field.textColor = .white
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        // The trailing edge yields while the label still has a zero frame, avoiding unsatisfiable constraints.
        let trailing = field.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        trailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            trailing,
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var fittingSize: NSSize {
        let size = field.intrinsicContentSize
        return NSSize(width: ceil(size.width) + 16, height: ceil(size.height) + 6)
    }
}
