import AVFoundation
import AppKit
import QuartzCore
import RecordingKit
import SwiftUI

// MARK: - Camera bubble

/// The floating camera bubble. In instant recordings it is part of the recorded screen; in studio recordings it is
/// only a preview for the presenter (the camera is recorded separately and placed in the editor).
@MainActor
final class CameraBubblePanel: NSPanel {
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let container = NSView()
    private var style: CameraStyle
    /// The area the bubble stays in: the recorded area, or the screen when the camera is recorded separately.
    private var area: CGRect
    /// The camera is recorded separately and placed in a corner of the movie, so the bubble snaps to corners to
    /// show where it will be. Otherwise the bubble is part of the recording and can go anywhere inside it.
    var snapsToCorners: Bool {
        didSet { if snapsToCorners, !oldValue { apply(style) } }
    }
    private(set) var corner: CameraCorner
    private var dragOffset: CGPoint?
    var onStyleChange: ((CameraStyle) -> Void)?
    /// The bubble was dropped nearest this corner.
    var onCornerChange: ((CameraCorner) -> Void)?

    static let inset: CGFloat = 24

    init(session: AVCaptureSession, style: CameraStyle, corner: CameraCorner, in area: CGRect, snapsToCorners: Bool) {
        self.style = style
        self.area = area
        self.corner = corner
        self.snapsToCorners = snapsToCorners
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        let side = style.size.bubbleSide
        let origin = Self.origin(of: corner, side: side, in: area)
        super.init(
            contentRect: CGRect(origin: origin, size: CGSize(width: side, height: side)), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Dragging is handled here so a dropped bubble can stay inside the area and settle into a corner.
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        setAccessibilityLabel(L("Camera"))

        container.wantsLayer = true
        container.layer?.masksToBounds = false
        previewLayer.videoGravity = .resizeAspectFill
        container.layer?.addSublayer(previewLayer)
        contentView = container
        apply(style)
    }

    override var canBecomeKey: Bool { false }

    func apply(_ style: CameraStyle) {
        self.style = style
        let side = style.size.bubbleSide
        var frame = self.frame
        if snapsToCorners {
            frame.origin = Self.origin(of: corner, side: side, in: area)
        } else {
            // Keep the bubble's corner nearest the area's edge in place while it changes size.
            frame.origin.x = corner.isLeft ? frame.minX : frame.maxX - side
            frame.origin.y = corner.isTop ? frame.maxY - side : frame.minY
        }
        frame.size = CGSize(width: side, height: side)
        setFrame(clamped(frame), display: true)
        let bounds = CGRect(origin: .zero, size: frame.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        previewLayer.cornerRadius = style.cornerRadius(side: side)
        previewLayer.masksToBounds = true
        previewLayer.borderWidth = style.showsBorder ? max(2, side * 0.018) : 0
        previewLayer.borderColor = NSColor.white.withAlphaComponent(0.95).cgColor
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = style.mirrored
        }
        container.layer?.shadowOpacity = style.showsShadow ? 0.4 : 0
        container.layer?.shadowRadius = side * 0.05
        container.layer?.shadowOffset = CGSize(width: 0, height: -side * 0.02)
        container.layer?.shadowPath = CGPath(
            roundedRect: bounds, cornerWidth: style.cornerRadius(side: side), cornerHeight: style.cornerRadius(side: side), transform: nil)
        CATransaction.commit()
    }

    /// Moves the bubble into a new area (the recorded area changed), keeping its corner.
    func move(into area: CGRect) {
        self.area = area
        let side = frame.width
        setFrame(clamped(CGRect(origin: Self.origin(of: corner, side: side, in: area), size: frame.size)), display: true)
    }

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) { beginDrag(at: NSEvent.mouseLocation) }

    override func mouseDragged(with event: NSEvent) { continueDrag(to: NSEvent.mouseLocation) }

    override func mouseUp(with event: NSEvent) { endDrag() }

    /// Starts moving the bubble with the pointer at `location` (screen coordinates).
    func beginDrag(at location: CGPoint) {
        dragOffset = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
    }

    /// Follows the pointer but never leaves the area, so an instant recording always shows the camera.
    func continueDrag(to location: CGPoint) {
        guard let dragOffset else { return }
        let origin = CGPoint(x: location.x - dragOffset.x, y: location.y - dragOffset.y)
        setFrameOrigin(clamped(CGRect(origin: origin, size: frame.size)).origin)
    }

    /// Drops the bubble: in studio recordings it settles into the nearest corner, where the camera will be.
    func endDrag() {
        guard dragOffset != nil else { return }
        dragOffset = nil
        let nearest = Self.nearestCorner(to: CGPoint(x: frame.midX, y: frame.midY), in: area)
        corner = nearest
        if snapsToCorners {
            let target = CGRect(origin: Self.origin(of: nearest, side: frame.width, in: area), size: frame.size)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                setFrame(target, display: true)
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.22
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    animator().setFrame(target, display: true)
                }
            }
        }
        onCornerChange?(nearest)
    }

    /// `frame` moved inside the area, a little away from its edges.
    private func clamped(_ frame: CGRect) -> CGRect {
        var frame = frame
        let margin: CGFloat = 8
        frame.origin.x = min(max(frame.origin.x, area.minX + margin), max(area.minX + margin, area.maxX - frame.width - margin))
        frame.origin.y = min(max(frame.origin.y, area.minY + margin), max(area.minY + margin, area.maxY - frame.height - margin))
        return frame
    }

    /// Bottom-left origin of a bubble of `side` in `corner` of `area` (screen coordinates, y up).
    static func origin(of corner: CameraCorner, side: CGFloat, in area: CGRect) -> CGPoint {
        CGPoint(
            x: corner.isLeft ? area.minX + inset : area.maxX - side - inset,
            y: corner.isTop ? area.maxY - side - inset : area.minY + inset)
    }

    /// The corner of `area` whose quarter contains `point`.
    static func nearestCorner(to point: CGPoint, in area: CGRect) -> CameraCorner {
        switch (point.x < area.midX, point.y >= area.midY) {
        case (true, true): .topLeft
        case (false, true): .topRight
        case (true, false): .bottomLeft
        case (false, false): .bottomRight
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        for size in CameraSize.allCases {
            let item = NSMenuItem(title: size.title, action: #selector(chooseSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size.rawValue
            item.state = style.size == size ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for shape in CameraShape.allCases {
            let item = NSMenuItem(title: shape.title, action: #selector(chooseShape(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = shape.rawValue
            item.state = style.shape == shape ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let mirror = NSMenuItem(title: L("Mirror"), action: #selector(toggleMirror), keyEquivalent: "")
        mirror.target = self
        mirror.state = style.mirrored ? .on : .off
        menu.addItem(mirror)
        NSMenu.popUpContextMenu(menu, with: event, for: container)
    }

    @objc private func chooseSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let size = CameraSize(rawValue: raw) else { return }
        var updated = style
        updated.size = size
        apply(updated)
        onStyleChange?(updated)
    }

    @objc private func chooseShape(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let shape = CameraShape(rawValue: raw) else { return }
        var updated = style
        updated.shape = shape
        apply(updated)
        onStyleChange?(updated)
    }

    @objc private func toggleMirror() {
        var updated = style
        updated.mirrored.toggle()
        apply(updated)
        onStyleChange?(updated)
    }
}

// MARK: - Pointer effects

/// Draws click ripples and an optional halo around the pointer on top of everything on one display, without taking
/// any clicks. Instant recordings include it, so the effects appear in the movie.
@MainActor
final class PointerEffectsWindow: NSWindow {
    private let halo = CAShapeLayer()
    private let effects: PointerEffects

    init(screen: NSScreen, effects: PointerEffects) {
        self.effects = effects
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        contentView = view
        halo.fillColor = NSColor.systemYellow.withAlphaComponent(0.32).cgColor
        halo.strokeColor = NSColor.systemYellow.withAlphaComponent(0.55).cgColor
        halo.lineWidth = 1.5
        halo.path = CGPath(ellipseIn: CGRect(x: -22, y: -22, width: 44, height: 44), transform: nil)
        halo.isHidden = !effects.highlightPointer
        view.layer?.addSublayer(halo)
    }

    override var canBecomeKey: Bool { false }

    /// Moves the halo to the pointer (AppKit global coordinates).
    func pointerMoved(to point: CGPoint) {
        guard effects.highlightPointer else { return }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.position = local
        halo.isHidden = !frame.contains(point)
        CATransaction.commit()
    }

    /// Plays a ripple where the mouse was pressed.
    func click(at point: CGPoint, button: PointerClick.Button) {
        guard effects.clickRipples, frame.contains(point), let root = contentView?.layer else { return }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let ring = CAShapeLayer()
        let radius: CGFloat = 36
        ring.path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: nil)
        ring.position = local
        let color: NSColor = button == .right ? .systemOrange : .white
        ring.fillColor = color.withAlphaComponent(0.18).cgColor
        ring.strokeColor = color.withAlphaComponent(0.95).cgColor
        ring.lineWidth = 3
        ring.shadowColor = NSColor.black.cgColor
        ring.shadowOpacity = 0.45
        ring.shadowRadius = 1.5
        ring.shadowOffset = .zero
        root.addSublayer(ring)
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.25 : 0.5
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.28
        scale.toValue = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.opacity = 0
        ring.add(group, forKey: "ripple")
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { ring.removeFromSuperlayer() }
    }
}

// MARK: - Keystrokes

@MainActor
@Observable
final class KeystrokeModel {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let label: String
    }

    var items: [Item] = []

    func add(_ label: String) {
        let item = Item(label: label)
        items.append(item)
        if items.count > 4 { items.removeFirst(items.count - 4) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            self?.items.removeAll { $0.id == item.id }
        }
    }
}

private struct KeystrokeStrip: View {
    var model: KeystrokeModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(model.items) { item in
                Text(item.label)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.78)))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.18), value: model.items)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 24)
    }
}

/// Shows pressed shortcuts at the bottom of the recorded area.
@MainActor
final class KeystrokePanel: NSPanel {
    let model = KeystrokeModel()

    init(area: CGRect) {
        let size = CGSize(width: min(area.width, 900), height: 120)
        super.init(
            contentRect: CGRect(x: area.midX - size.width / 2, y: area.minY, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = NSHostingView(rootView: KeystrokeStrip(model: model))
    }

    override var canBecomeKey: Bool { false }
}

// MARK: - Desktop icons

/// Covers Finder's desktop icons with the desktop picture while recording. It sits just above the icons and below
/// every window, so it hides the icons from the recording (and from view) without changing any Finder setting.
@MainActor
final class DesktopCoverWindow: NSWindow {
    init?(screen: NSScreen) {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen), let image = NSImage(contentsOf: url) else { return nil }
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        isOpaque = true
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        backgroundColor = (options[.fillColor] as? NSColor) ?? .black
        let imageView = NSImageView(frame: CGRect(origin: .zero, size: screen.frame.size))
        imageView.image = image
        let scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
        let clips = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        imageView.imageScaling = scaling
        imageView.wantsLayer = true
        if scaling == .scaleProportionallyUpOrDown, clips {
            // "Fill screen": scale to cover and crop, which an image view cannot do on its own.
            imageView.layer?.contents = image
            imageView.layer?.contentsGravity = .resizeAspectFill
            imageView.image = nil
        }
        contentView = imageView
    }

    override var canBecomeKey: Bool { false }
}

// MARK: - Area frame

/// A thin outline around the area being recorded, outside the area so it is not recorded itself.
@MainActor
final class RecordingAreaFrame: NSWindow {
    private let shape = CAShapeLayer()

    init(area: CGRect) {
        let inset: CGFloat = 4
        super.init(contentRect: area.insetBy(dx: -inset, dy: -inset), styleMask: [.borderless], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        shape.path = CGPath(rect: CGRect(origin: .zero, size: frame.size).insetBy(dx: 1.5, dy: 1.5), transform: nil)
        shape.fillColor = nil
        shape.lineWidth = 2
        shape.lineDashPattern = [6, 4]
        view.layer?.addSublayer(shape)
        contentView = view
        setRecording(false)
    }

    override var canBecomeKey: Bool { false }

    /// Red while recording, white while setting up.
    func setRecording(_ recording: Bool) {
        shape.strokeColor = (recording ? NSColor.systemRed : NSColor.white).withAlphaComponent(0.9).cgColor
        shape.shadowColor = NSColor.black.cgColor
        shape.shadowOpacity = 0.6
        shape.shadowRadius = 1
        shape.shadowOffset = .zero
    }
}

extension CameraCorner {
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }
}
