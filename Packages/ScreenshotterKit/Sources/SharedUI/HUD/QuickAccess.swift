import AppKit
import ExportKit
import SettingsKit
import SwiftUI

/// One button on a quick-access thumbnail.
public struct QuickAccessButton {
    public var title: String
    public var symbol: String
    public var action: () -> Void

    public init(title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }
}

/// Actions offered by a quick-access thumbnail.
public struct QuickAccessActions {
    /// Up to four buttons shown on hover, two per row.
    public var buttons: [QuickAccessButton]
    /// Clicking the thumbnail.
    public var open: () -> Void
    /// Returns a file URL for dragging (writing a temporary file if the capture was not saved).
    public var fileURL: () -> URL?
    /// Text in a corner badge, such as a recording's duration; nil shows no badge.
    public var badge: String?
    /// VoiceOver label of the thumbnail.
    public var accessibilityLabel: String

    public init(
        buttons: [QuickAccessButton], open: @escaping () -> Void, fileURL: @escaping () -> URL?, badge: String? = nil,
        accessibilityLabel: String? = nil
    ) {
        self.buttons = buttons
        self.open = open
        self.fileURL = fileURL
        self.badge = badge
        self.accessibilityLabel = accessibilityLabel ?? L("Capture preview")
    }

    /// The screenshot thumbnail: Copy, Save, Edit and Pin; clicking opens the editor.
    public init(copy: @escaping () -> Void, save: @escaping () -> Void, edit: @escaping () -> Void, pin: @escaping () -> Void, fileURL: @escaping () -> URL?) {
        self.init(
            buttons: [
                QuickAccessButton(title: L("Copy"), symbol: "doc.on.doc", action: copy),
                QuickAccessButton(title: L("Save"), symbol: "square.and.arrow.down", action: save),
                QuickAccessButton(title: L("Edit"), symbol: "pencil.tip.crop.circle", action: edit),
                QuickAccessButton(title: L("Pin"), symbol: "pin", action: pin),
            ], open: edit, fileURL: fileURL)
    }
}

/// Stack of floating thumbnails shown after captures (bottom corner of the screen).
@MainActor
public final class QuickAccessManager {
    public static let shared = QuickAccessManager()

    private var panels: [QuickAccessPanel] = []
    private let maximumVisible = 4
    private let settings: AppSettings

    public init(settings: AppSettings = .shared) {
        self.settings = settings
    }

    public func show(image: CGImage, pointScale: CGFloat, actions: QuickAccessActions) {
        let panel = QuickAccessPanel(image: image, pointScale: pointScale, actions: actions, manager: self)
        panels.insert(panel, at: 0)
        while panels.count > maximumVisible {
            panels.removeLast().dismiss(animated: false)
        }
        layout(animated: true, appearing: panel)
        let delay = settings.quickAccessAutoDismiss
        if delay > 0 { panel.scheduleAutoDismiss(after: delay) }
    }

    public func dismissAll() {
        for panel in panels { panel.dismiss(animated: false) }
        panels.removeAll()
    }

    /// Window numbers of visible thumbnails (excluded from captures).
    public var windowNumbers: [Int] { panels.map(\.windowNumber) }

    fileprivate func remove(_ panel: QuickAccessPanel) {
        panels.removeAll { $0 === panel }
        layout(animated: true, appearing: nil)
    }

    private func layout(animated: Bool, appearing: QuickAccessPanel?) {
        guard let screen = NSScreen.underMouse ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let margin: CGFloat = 16
        var y = visible.minY + margin
        let rightSide = settings.quickAccessPosition == .bottomRight
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for panel in panels {
            let size = panel.frame.size
            let x = rightSide ? visible.maxX - size.width - margin : visible.minX + margin
            let target = CGRect(x: x, y: y, width: size.width, height: size.height)
            if panel === appearing {
                let start = target.offsetBy(dx: rightSide ? size.width + margin : -(size.width + margin), dy: 0)
                panel.setFrame(reduceMotion ? target : start, display: false)
                panel.alphaValue = reduceMotion ? 1 : 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = reduceMotion ? 0 : 0.28
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(target, display: true)
                    panel.animator().alphaValue = 1
                }
            } else if animated && !reduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    panel.animator().setFrame(target, display: true)
                }
            } else {
                panel.setFrame(target, display: true)
            }
            y += size.height + 10
        }
    }
}

@MainActor
final class QuickAccessPanel: FloatingPanel {
    private let actions: QuickAccessActions
    private weak var manager: QuickAccessManager?
    private var dismissWorkItem: DispatchWorkItem?
    private var isHovering = false
    private var isDismissed = false

    init(image: CGImage, pointScale: CGFloat, actions: QuickAccessActions, manager: QuickAccessManager) {
        self.actions = actions
        self.manager = manager
        let maxSize = CGSize(width: 240, height: 170)
        let imageSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        let factor = min(maxSize.width / imageSize.width, maxSize.height / imageSize.height, 1)
        let thumbSize = CGSize(width: max(120, (imageSize.width * factor).rounded()), height: max(80, (imageSize.height * factor).rounded()))
        super.init(contentRect: CGRect(origin: .zero, size: thumbSize), level: WindowLevels.hud)
        hasShadow = true
        let model = QuickAccessViewModel()
        let thumbnail = ImageEncoder.thumbnail(of: image, maxPixelSize: 600) ?? image
        let buttons = actions.buttons.map { button in
            QuickAccessButton(title: button.title, symbol: button.symbol) { [weak self] in self?.perform(button.action) }
        }
        let view = QuickAccessView(
            image: NSImage(cgImage: thumbnail, size: thumbSize),
            model: model,
            buttons: buttons,
            badge: actions.badge,
            accessibilityText: actions.accessibilityLabel,
            onOpen: { [weak self] in self?.perform(actions.open) },
            onClose: { [weak self] in self?.dismiss(animated: true) },
            onHover: { [weak self] hovering in self?.setHovering(hovering) }
        )
        let host = DraggableHostingView(rootView: view)
        host.fileURLProvider = actions.fileURL
        host.dragImage = NSImage(cgImage: thumbnail, size: thumbSize)
        host.onDragEnded = { [weak self] in self?.dismiss(animated: true) }
        contentView = host
        setAccessibilityLabel(actions.accessibilityLabel)
    }

    private func perform(_ action: () -> Void) {
        action()
        dismiss(animated: true)
    }

    private func setHovering(_ hovering: Bool) {
        isHovering = hovering
        if hovering {
            dismissWorkItem?.cancel()
        } else {
            let delay = AppSettings.shared.quickAccessAutoDismiss
            if delay > 0 { scheduleAutoDismiss(after: max(2, delay / 2)) }
        }
    }

    func scheduleAutoDismiss(after seconds: TimeInterval) {
        dismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isHovering else { return }
            self.dismiss(animated: true)
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func dismiss(animated: Bool) {
        guard !isDismissed else { return }
        isDismissed = true
        dismissWorkItem?.cancel()
        manager?.remove(self)
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = 0.2
                self.animator().alphaValue = 0
            },
            completionHandler: {
                Task { @MainActor in self.orderOut(nil) }
            })
    }
}

@MainActor
@Observable
final class QuickAccessViewModel {
    var isHovering = false
}

private struct QuickAccessView: View {
    var image: NSImage
    var model: QuickAccessViewModel
    var buttons: [QuickAccessButton]
    var badge: String?
    var accessibilityText: String
    var onOpen: () -> Void
    var onClose: () -> Void
    var onHover: (Bool) -> Void

    var body: some View {
        ZStack {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
            if let badge, !model.isHovering {
                VStack {
                    Spacer()
                    HStack {
                        Label(badge, systemImage: "play.fill")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(.black.opacity(0.6)))
                        Spacer()
                    }
                }
                .padding(6)
            }
            if model.isHovering {
                Color.black.opacity(0.45)
                VStack(spacing: 6) {
                    ForEach(Array(stride(from: 0, to: buttons.count, by: 2)), id: \.self) { start in
                        HStack(spacing: 6) {
                            ForEach(start..<min(start + 2, buttons.count), id: \.self) { index in
                                pill(buttons[index].title, symbol: buttons[index].symbol, action: buttons[index].action)
                            }
                        }
                    }
                }
                VStack {
                    HStack {
                        Button(action: onClose) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .help(L("Close"))
                        .accessibilityLabel(L("Close"))
                        Spacer()
                    }
                    Spacer()
                }
                .padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { model.isHovering = hovering }
            onHover(hovering)
        }
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    private func pill(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(.white.opacity(0.22)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Hosting view that starts a file drag when the user drags the thumbnail.
final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    var fileURLProvider: (() -> URL?)?
    var dragImage: NSImage?
    var onDragEnded: (() -> Void)? {
        didSet { dragSource.onEnded = onDragEnded }
    }
    private let dragSource = FileDragSource()
    private var mouseDownPoint: CGPoint?

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4,
            let url = fileURLProvider?()
        else {
            super.mouseDragged(with: event)
            return
        }
        mouseDownPoint = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: dragImage)
        beginDraggingSession(with: [item], event: event, source: dragSource)
    }
}

/// Dragging source for capture files.
final class FileDragSource: NSObject, NSDraggingSource {
    var onEnded: (() -> Void)?

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { onEnded?() }
    }
}
