import AVFoundation
import AppKit
import CaptureKit
import OSLog
import RecordingKit
import SettingsKit
import SwiftUI

/// Options of a recording started from the URL scheme (or, later, the command line): no setup bar, optional fixed length.
public struct ScriptedRecording: Sendable {
    public var preferences: RecordingPreferences
    public var duration: Int?

    public init(preferences: RecordingPreferences, duration: Int?) {
        self.preferences = preferences
        self.duration = duration
    }
}

/// Drives one screen recording on screen: setup bar, countdown, live effects, controls and finishing.
@MainActor
public final class RecordingController {
    public enum Outcome {
        case finished(RecordingResult)
        case cancelled
        case failed(Error)
    }

    /// Recording state for the menu bar.
    public enum Status: Equatable {
        case setup
        case countdown(Int)
        case recording(TimeInterval)
        case paused(TimeInterval)
        case finishing
    }

    public var onStatusChange: ((Status) -> Void)?

    private let target: RecordingTarget
    private let targetFrame: CGRect
    private let targetScreen: NSScreen
    private let targetName: String
    private let settings: AppSettings
    private let captureService: ScreenCaptureService
    private let scripted: ScriptedRecording?
    private let completion: (Outcome) -> Void
    private let model = RecordingControlModel()
    private let logger = Logger(subsystem: "dev.screenshotter.Screenshotter", category: "Recording")

    private var barPanel: FloatingPanel?
    private var areaFrame: RecordingAreaFrame?
    private var camera: CameraSource?
    private var cameraBubble: CameraBubblePanel?
    private var effectWindows: [PointerEffectsWindow] = []
    private var keystrokePanel: KeystrokePanel?
    private var desktopCovers: [DesktopCoverWindow] = []
    private var liveInput: InputMonitor?
    private var session: RecordingSession?
    private var countdownTask: Task<Void, Never>?
    private var ticker: Timer?
    private var keyMonitor: Any?
    private var finished = false

    /// - Parameters:
    ///   - targetFrame: AppKit global frame of what is recorded (display, area or window).
    ///   - targetName: shown in the setup bar, such as "Safari" or "1280 × 720".
    public init(
        target: RecordingTarget, targetFrame: CGRect, targetScreen: NSScreen, targetName: String, settings: AppSettings = .shared,
        captureService: ScreenCaptureService, scripted: ScriptedRecording? = nil, completion: @escaping (Outcome) -> Void
    ) {
        self.target = target
        self.targetFrame = targetFrame
        self.targetScreen = targetScreen
        self.targetName = targetName
        self.settings = settings
        self.captureService = captureService
        self.scripted = scripted
        self.completion = completion
    }

    private var preferences: RecordingPreferences { scripted?.preferences ?? settings.recording }

    public var isRecording: Bool { model.isActive }

    /// True while the finished recording is being written; it can no longer be cancelled.
    public var isFinishing: Bool {
        if case .finishing = model.phase { return true }
        return false
    }

    private var isWindowTarget: Bool {
        if case .window = target { return true }
        return false
    }

    /// Window streams contain only the window, so an instant window recording with a camera or effects records the
    /// separate tracks and combines them automatically when it stops.
    private var composesAutomatically: Bool {
        let preferences = self.preferences
        let effects = preferences.effects
        return preferences.mode == .instant && isWindowTarget
            && (preferences.recordsCamera || effects.clickRipples || effects.highlightPointer || effects.showKeystrokes)
    }

    private var capturesSeparateTracks: Bool { preferences.mode == .studio || composesAutomatically }

    // MARK: - Lifecycle

    /// Shows the setup bar, or starts right away for scripted recordings.
    public func show() {
        model.microphones = CaptureDevices.microphones()
        model.cameras = CaptureDevices.cameras()
        model.targetDescription = targetName
        model.maximumDuration = scripted?.duration.map(TimeInterval.init)
        if case .area = target {
            let frame = RecordingAreaFrame(area: targetFrame)
            frame.orderFrontRegardless()
            areaFrame = frame
        }
        showBar()
        syncCamera()
        if scripted != nil {
            beginCountdown(seconds: 0)
        } else {
            model.phase = .setup
            onStatusChange?(.setup)
            installKeyMonitor()
        }
    }

    public func start() {
        guard model.phase == .setup else { return }
        if preferences.effects.showKeystrokes, !InputMonitor.canMonitorKeys {
            InputMonitor.requestKeyMonitoring()
            ToastPresenter.shared.show(
                L("Allow Input Monitoring to show keystrokes"), symbol: "keyboard",
                detail: L("System Settings ▸ Privacy & Security ▸ Input Monitoring. Recording continues without keystrokes."), duration: 5)
        }
        beginCountdown(seconds: preferences.countdownSeconds)
    }

    public func stop() {
        guard let session, model.isActive else { return }
        countdownTask?.cancel()
        ticker?.invalidate()
        model.phase = .finishing(0)
        onStatusChange?(.finishing)
        stopLiveEffects()
        areaFrame?.orderOut(nil)
        let composes = composesAutomatically
        let preferences = self.preferences
        let model = self.model
        Task {
            do {
                var result = try await session.stop { progress in
                    let value = progress * (composes ? 0.3 : 1)
                    Task { @MainActor in model.phase = .finishing(value) }
                }
                if composes {
                    result = try await self.composeInstantMovie(from: result, preferences: preferences)
                }
                self.finish(.finished(result))
            } catch {
                self.logger.error("Recording failed: \(error.localizedDescription, privacy: .public)")
                self.finish(.failed(error))
            }
        }
    }

    public func togglePause() {
        guard let session else { return }
        switch session.state {
        case .recording:
            session.pause()
            model.phase = .paused
        case .paused:
            session.resume()
            model.phase = .recording
        default:
            break
        }
        areaFrame?.setRecording(model.phase == .recording)
        publishStatus()
    }

    /// Stops and throws away the recording (or closes the setup bar). Ignored while the movie is being saved.
    public func cancel() {
        guard !isFinishing else { return }
        countdownTask?.cancel()
        guard let session else {
            finish(.cancelled)
            return
        }
        Task {
            await session.cancel()
            self.finish(.cancelled)
        }
    }

    /// Discards what was recorded and starts again with a fresh countdown.
    private func restart() {
        guard let session else { return }
        ticker?.invalidate()
        stopLiveEffects()
        self.session = nil
        Task {
            await session.cancel()
            model.elapsed = 0
            model.phase = .setup
            beginCountdown(seconds: preferences.countdownSeconds)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard !finished else { return }
        finished = true
        countdownTask?.cancel()
        ticker?.invalidate()
        stopLiveEffects()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        camera?.stop()
        camera = nil
        cameraBubble?.orderOut(nil)
        cameraBubble = nil
        areaFrame?.orderOut(nil)
        barPanel?.orderOut(nil)
        barPanel = nil
        completion(outcome)
    }

    // MARK: - Countdown and start

    private func beginCountdown(seconds: Int) {
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            guard let self else { return }
            var remaining = seconds
            while remaining > 0 {
                self.model.phase = .countdown(remaining)
                self.onStatusChange?(.countdown(remaining))
                NSSound(named: NSSound.Name("Tink"))?.play()
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                remaining -= 1
            }
            await self.startSession()
        }
    }

    private func startSession() async {
        var request = preferences.request(for: target)
        if capturesSeparateTracks { request.mode = .studio }
        if let duration = scripted?.duration { request.maximumDuration = TimeInterval(duration) }
        if request.recordsCamera, camera == nil {
            await prepareCamera()
            if camera == nil { request.recordsCamera = false }
        }
        if let cameraBubble { request.cameraCorner = cameraBubble.corner }
        startLiveEffects(for: request)
        let directory = Self.workingDirectory(studio: request.mode == .studio)
        let session = RecordingSession(
            request: request, captureService: captureService, workingDirectory: directory,
            includedWindowNumbers: { [weak self] in self?.includedWindowNumbers(studio: request.mode == .studio) ?? [] }, camera: camera)
        session.onMicrophoneLevel = { [weak self] level in self?.model.microphoneLevel = level }
        session.onAutoStop = { [weak self] reason in self?.handleAutoStop(reason) }
        session.onWarning = { [weak self] warning in self?.show(warning) }
        session.isMicrophoneMuted = model.microphoneMuted
        self.session = session
        do {
            try await session.start()
            model.hasMicrophone = session.hasMicrophone
            model.hasCamera = request.recordsCamera
            model.phase = .recording
            areaFrame?.setRecording(true)
            startTicker()
            publishStatus()
        } catch {
            self.session = nil
            stopLiveEffects()
            logger.error("Recording could not start: \(error.localizedDescription, privacy: .public)")
            finish(.failed(error))
        }
    }

    /// The app's own windows a recording includes: everything visible for instant, only the desktop cover for studio.
    private func includedWindowNumbers(studio: Bool) -> [Int] {
        var windows = desktopCovers.map(\.windowNumber)
        guard !studio else { return windows }
        windows += effectWindows.map(\.windowNumber)
        if let keystrokePanel { windows.append(keystrokePanel.windowNumber) }
        if let cameraBubble, !model.cameraHidden { windows.append(cameraBubble.windowNumber) }
        return windows
    }

    /// Where recordings are written while they run (they move to the save folder when finished).
    public static var recordingsDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.screenshotter.Screenshotter", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    static func workingDirectory(studio: Bool) -> URL {
        let name = UUID().uuidString + (studio ? ".\(StudioProject.fileExtension)" : "")
        return recordingsDirectory.appendingPathComponent(name, isDirectory: true)
    }

    private func startTicker() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.session else { return }
                self.model.elapsed = session.elapsed
                self.publishStatus()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func publishStatus() {
        switch model.phase {
        case .recording: onStatusChange?(.recording(model.elapsed))
        case .paused: onStatusChange?(.paused(model.elapsed))
        default: break
        }
    }

    private func handleAutoStop(_ reason: RecordingAutoStopReason) {
        switch reason {
        case .maximumDuration:
            break
        case .lowDiskSpace:
            ToastPresenter.shared.show(L("Recording stopped: the disk is almost full"), symbol: "externaldrive.badge.exclamationmark", duration: 5)
        case .captureEnded:
            ToastPresenter.shared.show(L("Recording stopped"), symbol: "stop.circle", detail: L("The recorded window or display is no longer available."))
        }
        stop()
    }

    private func show(_ warning: RecordingWarning) {
        switch warning {
        case .reducedFrameRate(let rate):
            ToastPresenter.shared.show(
                L("Recording at a lower frame rate"), symbol: "thermometer.high", detail: LF("Your Mac is hot, so it now records at %lld fps.", rate),
                duration: 4)
        case .restoredFrameRate(let rate):
            ToastPresenter.shared.show(LF("Back to %lld fps", rate), symbol: "thermometer.medium")
        case .lowDiskSpace:
            break
        case .droppedFrames:
            logger.notice("The encoder dropped frames")
        }
    }

    // MARK: - Camera

    /// Starts or stops the camera preview to match the camera toggle.
    private func syncCamera() {
        if preferences.recordsCamera {
            if camera == nil { Task { await prepareCamera() } }
        } else if camera != nil, session == nil {
            camera?.stop()
            camera = nil
            cameraBubble?.orderOut(nil)
            cameraBubble = nil
        }
    }

    private func prepareCamera() async {
        guard camera == nil else { return }
        guard await CaptureDevices.requestAccess(for: .video) else {
            ToastPresenter.shared.show(
                L("Camera access is off"), symbol: "video.slash", detail: L("Allow it in System Settings ▸ Privacy & Security ▸ Camera."), duration: 5)
            if scripted == nil { settings.recording.recordsCamera = false }
            return
        }
        do {
            let source = try CameraSource(deviceID: preferences.cameraID)
            source.start()
            camera = source
            let bubble = CameraBubblePanel(
                session: source.session, style: preferences.cameraStyle, corner: preferences.cameraCorner, in: bubbleAnchor,
                snapsToCorners: capturesSeparateTracks)
            bubble.onStyleChange = { [weak self] style in
                guard let self, self.scripted == nil else { return }
                self.settings.recording.cameraStyle = style
            }
            bubble.onCornerChange = { [weak self] corner in
                guard let self else { return }
                // A studio recording places the camera where the bubble was dropped, even mid-recording.
                self.session?.cameraCorner = corner
                if self.scripted == nil { self.settings.recording.cameraCorner = corner }
            }
            bubble.orderFrontRegardless()
            cameraBubble = bubble
            if let session, session.state == .recording || session.state == .paused { await session.refreshIncludedWindows() }
        } catch {
            ToastPresenter.shared.show(L("The camera is not available"), symbol: "video.slash", detail: error.localizedDescription, duration: 4)
        }
    }

    /// Where the bubble goes: inside the recorded area when it is part of the movie, otherwise near it.
    private var bubbleAnchor: CGRect {
        isWindowTarget ? targetScreen.visibleFrame : targetFrame.intersection(targetScreen.frame)
    }

    private func toggleCameraVisibility() {
        guard let cameraBubble else { return }
        model.cameraHidden.toggle()
        if model.cameraHidden { cameraBubble.orderOut(nil) } else { cameraBubble.orderFrontRegardless() }
        if let session { Task { await session.refreshIncludedWindows() } }
    }

    // MARK: - Live effects

    private func startLiveEffects(for request: RecordingRequest) {
        if request.hidesDesktopIcons {
            desktopCovers = NSScreen.screens.compactMap { DesktopCoverWindow(screen: $0) }
            desktopCovers.forEach { $0.orderFrontRegardless() }
        }
        // Studio recordings draw effects in the editor instead; instant recordings show them on screen.
        guard request.mode == .instant else { return }
        let effects = request.effects
        let showsPointerEffects = effects.clickRipples || effects.highlightPointer
        let showsKeys = effects.showKeystrokes && InputMonitor.canMonitorKeys
        guard showsPointerEffects || showsKeys else { return }
        if showsPointerEffects {
            effectWindows = [PointerEffectsWindow(screen: targetScreen, effects: effects)]
            effectWindows.forEach { $0.orderFrontRegardless() }
        }
        if showsKeys {
            let panel = KeystrokePanel(area: targetFrame.intersection(targetScreen.frame))
            panel.orderFrontRegardless()
            keystrokePanel = panel
        }
        let monitor = InputMonitor(keystrokeFilter: showsKeys ? effects.keystrokeFilter : nil, samplesPointer: effects.highlightPointer)
        monitor.onClick = { [weak self] click in
            guard click.isDown else { return }
            self?.effectWindows.forEach { $0.click(at: click.location, button: click.button) }
        }
        monitor.onPointerSample = { [weak self] point, _ in self?.effectWindows.forEach { $0.pointerMoved(to: point) } }
        monitor.onKeystroke = { [weak self] keystroke in self?.keystrokePanel?.model.add(keystroke.label) }
        monitor.start()
        liveInput = monitor
    }

    private func stopLiveEffects() {
        liveInput?.stop()
        liveInput = nil
        effectWindows.forEach { $0.orderOut(nil) }
        effectWindows.removeAll()
        keystrokePanel?.orderOut(nil)
        keystrokePanel = nil
        desktopCovers.forEach { $0.orderOut(nil) }
        desktopCovers.removeAll()
    }

    // MARK: - Automatic composition

    /// Turns the separate tracks of an instant window recording into a finished movie with the camera and effects.
    private func composeInstantMovie(from result: RecordingResult, preferences: RecordingPreferences) async throws -> RecordingResult {
        var project = try StudioProject.open(result.fileURL)
        project.edit.frame.isEnabled = false
        project.edit.zoomSegments = []
        project.edit.camera.style = preferences.cameraStyle
        project.edit.cursor = CursorLayout(
            isVisible: preferences.showsCursor, scale: 1, smoothing: 0, hidesWhenIdle: false, clickRipples: preferences.effects.clickRipples,
            highlight: preferences.effects.highlightPointer)
        project.edit.showsKeystrokes = preferences.effects.showKeystrokes
        let directory = Self.workingDirectory(studio: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("Recording.mp4")
        try await MovieExporter.export(
            project: project, options: ExportOptions(format: .mp4(preferences.codec), sizePreset: preferences.sizePreset, quality: preferences.quality),
            to: destination
        ) { [model] progress in
            Task { @MainActor in model.phase = .finishing(0.3 + progress * 0.7) }
        }
        try? FileManager.default.removeItem(at: result.fileURL)
        let asset = AVURLAsset(url: destination)
        let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? CGSize(width: result.pixelWidth, height: result.pixelHeight)
        var composed = result
        composed.fileURL = destination
        composed.mode = .instant
        composed.pixelWidth = Int(size.width)
        composed.pixelHeight = Int(size.height)
        composed.fileSize = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        return composed
    }

    // MARK: - Bar

    private func showBar() {
        let actions = RecordingControlActions(
            start: { [weak self] in self?.start() },
            stop: { [weak self] in self?.stop() },
            togglePause: { [weak self] in self?.togglePause() },
            restart: { [weak self] in self?.restart() },
            discard: { [weak self] in self?.cancel() },
            toggleMute: { [weak self] in
                guard let self else { return }
                self.model.microphoneMuted.toggle()
                self.session?.isMicrophoneMuted = self.model.microphoneMuted
            },
            toggleCameraVisibility: { [weak self] in self?.toggleCameraVisibility() },
            preferencesChanged: { [weak self] in
                guard let self else { return }
                self.syncCamera()
                self.cameraBubble?.snapsToCorners = self.capturesSeparateTracks
                self.cameraBubble?.apply(self.preferences.cameraStyle)
                self.layoutBar()
            },
            showMicrophoneModes: { CaptureDevices.showMicrophoneModes() },
            showVideoEffects: { CaptureDevices.showVideoEffects() }
        )
        let host = NSHostingView(rootView: RecordingControlBar(model: model, settings: settings, actions: actions))
        host.sizingOptions = [.intrinsicContentSize]
        let panel = FloatingPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize), level: WindowLevels.hud, allowsKey: scripted == nil)
        panel.contentView = host
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.setAccessibilityLabel(L("Recording controls"))
        barPanel = panel
        layoutBar()
        if scripted == nil {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        // Resize the panel whenever the bar's content changes (setup, recording, finishing).
        withObservationTracking {
            _ = model.phase
            _ = model.hasCamera
            _ = model.hasMicrophone
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.layoutBarAndObserve() }
        }
    }

    private func layoutBarAndObserve() {
        layoutBar()
        withObservationTracking {
            _ = model.phase
            _ = model.hasCamera
            _ = model.hasMicrophone
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.layoutBarAndObserve() }
        }
    }

    /// Places the bar under the recorded area, above it, or inside its bottom edge — whichever fits.
    private func layoutBar() {
        guard let panel = barPanel, let host = panel.contentView else { return }
        let size = host.fittingSize
        let visible = targetScreen.visibleFrame
        let area = targetFrame.intersection(targetScreen.frame)
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 4)
        if origin.y < visible.minY {
            origin.y = area.maxY + 4
            if origin.y + size.height > visible.maxY { origin.y = max(visible.minY, area.minY + 12) }
        }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        if panel.frame.size != size || panel.frame.origin == .zero {
            panel.setFrame(CGRect(origin: origin, size: size), display: true)
        } else {
            panel.setContentSize(size)
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {  // Escape
                switch self.model.phase {
                case .setup, .countdown:
                    self.cancel()
                    return nil
                default:
                    return event
                }
            }
            return event
        }
    }
}
