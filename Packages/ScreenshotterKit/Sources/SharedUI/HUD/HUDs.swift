import AppKit
import SettingsKit
import SwiftUI

// MARK: - Toast

/// Short, non-interactive confirmation shown near the bottom of the active screen ("Copied to clipboard").
@MainActor
public final class ToastPresenter {
    public static let shared = ToastPresenter()

    private var panel: FloatingPanel?
    private var hideWorkItem: DispatchWorkItem?

    public func show(_ message: String, symbol: String = "checkmark.circle.fill", detail: String? = nil, duration: TimeInterval = 1.6) {
        let view = ToastView(message: message, detail: detail, symbol: symbol)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let screen = NSScreen.underMouse ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let frame = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 80, width: size.width, height: size.height)

        let panel = self.panel ?? FloatingPanel(contentRect: frame, level: WindowLevels.hud)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.contentView = host
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        NSAccessibility.post(
            element: host, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])

        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
            panel.animator().alphaValue = 1
        }
        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func hide() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25
                panel.animator().alphaValue = 0
            },
            completionHandler: {
                Task { @MainActor in panel.orderOut(nil) }
            })
    }
}

private struct ToastView: View {
    var message: String
    var detail: String?
    var symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(message).font(.system(size: 13, weight: .semibold))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: 420)
        .background(HUDBackground(cornerRadius: 14))
        .padding(14)
    }
}

// MARK: - Countdown

/// Large countdown shown before a timed capture.
@MainActor
public final class CountdownPresenter {
    private var panel: FloatingPanel?
    private var task: Task<Void, Never>?

    public init() {}

    /// Shows a countdown of `seconds`, then calls `completion` (after the HUD is gone so it is not captured).
    public func start(seconds: Int, completion: @escaping @MainActor () -> Void, cancelled: @escaping @MainActor () -> Void) {
        var remaining = seconds
        let model = CountdownModel(value: remaining)
        let host = NSHostingView(
            rootView: CountdownView(
                model: model,
                onCancel: { [weak self] in
                    self?.stop()
                    cancelled()
                }))
        let size = CGSize(width: 150, height: 170)
        let screen = NSScreen.underMouse ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let panel = FloatingPanel(
            contentRect: CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height),
            level: WindowLevels.hud)
        panel.contentView = host
        panel.hasShadow = false
        panel.orderFrontRegardless()
        self.panel = panel

        task = Task { @MainActor [weak self] in
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                remaining -= 1
                if remaining > 0 {
                    model.value = remaining
                    NSSound(named: NSSound.Name("Tink"))?.play()
                }
            }
            self?.hidePanel()
            // Wait for the window server to remove the HUD before capturing.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            completion()
        }
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        panel = nil
    }

    public func stop() {
        task?.cancel()
        task = nil
        hidePanel()
    }
}

@MainActor
@Observable
final class CountdownModel {
    var value: Int
    init(value: Int) { self.value = value }
}

private struct CountdownView: View {
    var model: CountdownModel
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("\(model.value)")
                .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(.snappy, value: model.value)
            Button(L("Cancel"), action: onCancel)
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .medium))
        }
        .frame(width: 122, height: 142)
        .background(HUDBackground(cornerRadius: 24))
        .padding(14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(LF("Capturing in %lld seconds", model.value))
    }
}

// MARK: - All-in-one capture HUD

public extension CaptureMode {
    var title: String {
        switch self {
        case .area: L("Area")
        case .window: L("Window")
        case .fullscreen: L("Fullscreen")
        case .scrolling: L("Scrolling")
        case .text: L("Text")
        case .recording: L("Record")
        }
    }
}

/// Floating panel that lets the user pick a capture mode and an optional timer.
@MainActor
public final class CaptureModeHUD {
    private var panel: FloatingPanel?
    private var monitor: Any?

    public init() {}

    public var isVisible: Bool { panel?.isVisible == true }

    /// The HUD content without a panel (used by UI snapshot tests).
    static func previewContent() -> some View {
        CaptureModeHUDView(onSelect: { _, _ in }, onClose: {})
    }

    public func show(onSelect: @escaping @MainActor (CaptureMode, Int) -> Void) {
        dismiss()
        let view = CaptureModeHUDView(
            onSelect: { [weak self] mode, delay in
                self?.dismiss()
                onSelect(mode, delay)
            },
            onClose: { [weak self] in self?.dismiss() }
        )
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let screen = NSScreen.underMouse ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let frame = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 120, width: size.width, height: size.height)
        let panel = FloatingPanel(contentRect: frame, level: WindowLevels.hud, allowsKey: true)
        panel.contentView = host
        panel.hasShadow = false
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }
            if event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            if let index = Int(event.charactersIgnoringModifiers ?? ""), (1...CaptureMode.allCases.count).contains(index) {
                let mode = CaptureMode.allCases[index - 1]
                self.dismiss()
                onSelect(mode, 0)
                return nil
            }
            return event
        }
    }

    public func dismiss() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct CaptureModeHUDView: View {
    var onSelect: (CaptureMode, Int) -> Void
    var onClose: () -> Void
    @State private var delay = 0

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(CaptureMode.allCases.enumerated()), id: \.element) { index, mode in
                Button {
                    onSelect(mode, delay)
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 20, weight: .regular))
                            .frame(height: 24)
                        Text(mode.title).font(.system(size: 11, weight: .medium))
                    }
                    .frame(width: 74, height: 62)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HUDTileButtonStyle())
                .help("\(mode.title) (\(index + 1))")
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
            }
            Divider().frame(height: 46).padding(.horizontal, 4)
            Menu {
                Picker(L("Timer"), selection: $delay) {
                    Text(L("No Timer")).tag(0)
                    Text(LF("%lld Seconds", 3)).tag(3)
                    Text(LF("%lld Seconds", 5)).tag(5)
                    Text(LF("%lld Seconds", 10)).tag(10)
                }
                .pickerStyle(.inline)
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: delay == 0 ? "timer" : "\(min(delay, 50)).circle")
                        .font(.system(size: 20))
                        .frame(height: 24)
                    Text(delay == 0 ? L("Timer") : LF("%lld s", delay)).font(.system(size: 11, weight: .medium))
                }
                .frame(width: 62, height: 62)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Delay the capture"))
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("Close (Esc)"))
            .padding(.leading, 2)
        }
        .padding(10)
        .background(HUDBackground(cornerRadius: 16))
        .padding(14)
    }
}

private struct HUDTileButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Color.accentColor.opacity(0.35) : (hovering ? Color.primary.opacity(0.1) : Color.clear))
            )
            .onHover { hovering = $0 }
    }
}
