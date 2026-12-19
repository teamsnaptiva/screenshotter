import AppKit
import ApplicationServices
import CoreGraphics

/// A mouse button press or release, in AppKit global coordinates.
public struct PointerClick: Equatable, Sendable {
    public enum Button: String, Codable, Sendable {
        case left, right, other
    }

    public var location: CGPoint
    public var button: Button
    public var isDown: Bool
    public var hostTime: HostSeconds

    public init(location: CGPoint, button: Button, isDown: Bool, hostTime: HostSeconds) {
        self.location = location
        self.button = button
        self.isDown = isDown
        self.hostTime = hostTime
    }
}

/// Seconds on the host clock.
public typealias HostSeconds = Double

/// A key press worth showing, already formatted.
public struct Keystroke: Equatable, Sendable {
    public var label: String
    public var hostTime: HostSeconds

    public init(label: String, hostTime: HostSeconds) {
        self.label = label
        self.hostTime = hostTime
    }
}

/// Watches the pointer, clicks and (when allowed) key presses during a recording.
///
/// Clicks come from global event monitors, which need no permission. Keys need Input Monitoring and come from a
/// listen-only event tap that never sees typing in password fields (secure input) and never alters events.
@MainActor
public final class InputMonitor {
    public var onClick: ((PointerClick) -> Void)?
    public var onKeystroke: ((Keystroke) -> Void)?
    /// Pointer position (AppKit global) sampled once per display frame while monitoring.
    public var onPointerSample: ((CGPoint, HostSeconds) -> Void)?

    private let keystrokeFilter: KeystrokeFilter?
    private let samplesPointer: Bool
    private var monitors: [Any] = []
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var sampleTimer: Timer?
    private var tapContext: TapContext?

    /// - Parameters:
    ///   - keystrokeFilter: which keys to report; nil does not watch the keyboard at all.
    ///   - samplesPointer: reports the pointer position 60 times a second.
    public init(keystrokeFilter: KeystrokeFilter?, samplesPointer: Bool) {
        self.keystrokeFilter = keystrokeFilter
        self.samplesPointer = samplesPointer
    }

    /// Whether the app may read key presses (System Settings ▸ Privacy & Security ▸ Input Monitoring).
    public nonisolated static var canMonitorKeys: Bool { CGPreflightListenEventAccess() }

    /// Asks for Input Monitoring; the system shows its prompt the first time and lists the app in System Settings.
    @discardableResult
    public nonisolated static func requestKeyMonitoring() -> Bool { CGRequestListenEventAccess() }

    public func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handleMouse(event) }
            })
        {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handleMouse(event) }
                return event
            })
        {
            monitors.append(local)
        }
        if keystrokeFilter != nil, Self.canMonitorKeys { installKeyTap() }
        if samplesPointer {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onPointerSample?(NSEvent.mouseLocation, HostClock.now.seconds)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            sampleTimer = timer
        }
    }

    public func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        sampleTimer?.invalidate()
        sampleTimer = nil
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        eventTap = nil
        runLoopSource = nil
        tapContext = nil
    }

    private func handleMouse(_ event: NSEvent) {
        let button: PointerClick.Button
        let isDown: Bool
        switch event.type {
        case .leftMouseDown: (button, isDown) = (.left, true)
        case .leftMouseUp: (button, isDown) = (.left, false)
        case .rightMouseDown: (button, isDown) = (.right, true)
        case .rightMouseUp: (button, isDown) = (.right, false)
        case .otherMouseDown: (button, isDown) = (.other, true)
        case .otherMouseUp: (button, isDown) = (.other, false)
        default: return
        }
        onClick?(PointerClick(location: NSEvent.mouseLocation, button: button, isDown: isDown, hostTime: HostClock.now.seconds))
    }

    // MARK: - Keys

    /// Bridges the C event tap callback back to the monitor.
    private final class TapContext {
        weak var monitor: InputMonitor?
        var tap: CFMachPort?
        init(monitor: InputMonitor) { self.monitor = monitor }
    }

    private func installKeyTap() {
        let context = TapContext(monitor: self)
        let mask = (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let context = Unmanaged<TapContext>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = context.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let flags = event.flags
            let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers
            MainActor.assumeIsolated {
                context.monitor?.handleKey(keyCode: keyCode, characters: characters, flags: flags, isRepeat: isRepeat)
            }
            return Unmanaged.passUnretained(event)
        }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: CGEventMask(mask), callback: callback,
                userInfo: Unmanaged.passUnretained(context).toOpaque())
        else { return }
        context.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        tapContext = context
    }

    private func handleKey(keyCode: Int, characters: String?, flags: CGEventFlags, isRepeat: Bool) {
        guard let filter = keystrokeFilter, !isRepeat, !KeystrokeFormatter.isSecureInputActive else { return }
        var modifiers: KeyModifiers = []
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        guard let label = KeystrokeFormatter.label(keyCode: keyCode, characters: characters, modifiers: modifiers, filter: filter) else { return }
        onKeystroke?(Keystroke(label: label, hostTime: HostClock.now.seconds))
    }
}
