import AnnotationKit
import AppKit
import CaptureKit
import ExportKit
import KeyboardShortcuts
import OSLog
import Observation
import RecordingKit
import SettingsKit
import SharedUI
import UniformTypeIdentifiers

/// Wires capture, annotation, output and app-level UI together.
@MainActor
final class AppCoordinator {
    let settings: AppSettings
    let captureService = ScreenCaptureService()
    let history: HistoryStore
    private let renderer = AnnotationRenderer()
    let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.screenshotter.Screenshotter", category: "App")
    lazy var menuBar = MenuBarController(coordinator: self)
    let updater = UpdaterController()

    var overlay: OverlayController?
    private var scrolling: ScrollingCaptureController?
    private let countdown = CountdownPresenter()
    private let modeHUD = CaptureModeHUD()
    var isBusy = false
    /// The recording in progress (or being set up).
    var recording: RecordingController?
    /// Open recording editor windows.
    var recordingEditors: [RecordingEditorWindowController] = []
    /// Open movie trim windows.
    var trimEditors: [MovieTrimWindowController] = []
    /// Recordings being saved and added to the history.
    var deliveringRecordings = 0

    private var editors: [EditorWindowController] = []
    private var historyWindow: HistoryWindowController?
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?
    private var windowObserver: NSObjectProtocol?

    init(settings: AppSettings) {
        self.settings = settings
        history = HistoryStore()
    }

    // MARK: - Startup

    func start() {
        applyHistorySettings()
        applyAppearance()
        updateActivationPolicy()
        menuBar.install()
        registerHotkeys()
        RecentDocumentsMenu.shared.open = { [weak self] url in self?.openFile(url) }
        PinManager.shared.actions = PinActions(
            save: { [weak self] image, scale in self?.saveFromPin(image, scale: scale) },
            edit: { [weak self] image, scale in self?.openEditor(AnnotationDocument(baseImage: image, scale: scale)) }
        )
        PinManager.shared.onChange = { [weak self] in self?.menuBar.refresh() }
        captureService.includedOwnWindowNumbers = { PinManager.shared.windowNumbers }
        observeSettings()
        windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                DispatchQueue.main.async { self?.updateActivationPolicy() }
            }
        }
        recoverAutosaves()
        recoverInterruptedRecordings()

        if !settings.hasCompletedOnboarding {
            showOnboarding(permissionOnly: false)
        } else {
            captureService.warmUp()
        }
    }

    func prepareForTermination() {
        history.flush()
    }

    /// Whether quitting has to wait: a recording in progress is stopped and saved first.
    func finishRecordingBeforeQuitting(_ done: @escaping () -> Void) -> Bool {
        guard let recording else { return false }
        if recording.isRecording {
            recording.stop()
        } else if !recording.isFinishing {
            recording.cancel()
            return false
        }
        Task {
            // Wait for the movie to be written, moved and added to the history (at most a minute).
            for _ in 0..<600 where self.recording != nil || self.deliveringRecordings > 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            self.history.flush()
            done()
        }
        return true
    }

    private func registerHotkeys() {
        KeyboardShortcuts.onKeyDown(for: .captureArea) { [weak self] in self?.startCapture(.area) }
        KeyboardShortcuts.onKeyDown(for: .captureWindow) { [weak self] in self?.startCapture(.window) }
        KeyboardShortcuts.onKeyDown(for: .captureFullscreen) { [weak self] in self?.startCapture(.fullscreen) }
        KeyboardShortcuts.onKeyDown(for: .captureScrolling) { [weak self] in self?.startCapture(.scrolling) }
        KeyboardShortcuts.onKeyDown(for: .captureText) { [weak self] in self?.startCapture(.text) }
        KeyboardShortcuts.onKeyDown(for: .repeatLastCapture) { [weak self] in self?.repeatLastCapture() }
        KeyboardShortcuts.onKeyDown(for: .allInOne) { [weak self] in self?.showAllInOne() }
        KeyboardShortcuts.onKeyDown(for: .openHistory) { [weak self] in self?.openHistory() }
        KeyboardShortcuts.onKeyDown(for: .recordScreen) { [weak self] in self?.toggleRecording(.area) }
        KeyboardShortcuts.onKeyDown(for: .recordFullscreen) { [weak self] in self?.toggleRecording(.fullscreen) }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.values.showDockIcon
            _ = settings.values.appearance
            _ = settings.values.menuBarIcon
            _ = settings.values.historyLimit
            _ = settings.values.historyMaxAgeDays
            _ = settings.values.lastRegion
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.applyAppStateChange()
                self.observeSettings()
            }
        }
    }

    func applyAppStateChange() {
        applyAppearance()
        applyHistorySettings()
        updateActivationPolicy()
        menuBar.refresh()
    }

    private func applyAppearance() {
        switch settings.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func applyHistorySettings() {
        history.maximumItems = settings.historyLimit
        history.maximumAgeDays = settings.historyMaxAgeDays
    }

    /// Shows the Dock icon while app windows are open (or always, if the user asked for it).
    func updateActivationPolicy() {
        let appWindows: [NSWindow?] =
            editors.map(\.window) + recordingEditors.map(\.window) + trimEditors.map(\.window)
            + [historyWindow?.window, settingsWindow?.window, onboardingWindow?.window]
        let hasVisibleWindow = appWindows.contains { $0?.isVisible == true }
        let policy: NSApplication.ActivationPolicy = (settings.showDockIcon || hasVisibleWindow) ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if policy == .regular { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    // MARK: - Permission

    func ensurePermission() -> Bool {
        if ScreenPermission.isGranted { return true }
        showOnboarding(permissionOnly: settings.hasCompletedOnboarding)
        return false
    }

    func showOnboarding(permissionOnly: Bool) {
        if let onboardingWindow {
            onboardingWindow.present()
            return
        }
        let controller = OnboardingWindowController(settings: settings, permissionOnly: permissionOnly)
        controller.onFinish = { [weak self] in
            self?.onboardingWindow = nil
            self?.captureService.warmUp()
            self?.updateActivationPolicy()
        }
        onboardingWindow = controller
        updateActivationPolicyAfterShowing { controller.present() }
    }

    private func updateActivationPolicyAfterShowing(_ show: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        show()
        updateActivationPolicy()
    }

    // MARK: - Capture entry points

    /// Starts a capture. `actions` overrides the configured after-capture actions (URL scheme).
    func startCapture(_ mode: CaptureMode, delay: Int = 0, actions: [PostCaptureAction]? = nil) {
        if mode == .recording, delay == 0 {
            toggleRecording(.area)
            return
        }
        guard recording == nil else {
            logger.notice("Capture \(mode.rawValue, privacy: .public) ignored while recording")
            return
        }
        guard !isBusy else {
            logger.notice("Capture \(mode.rawValue, privacy: .public) requested while busy; cancelling the current overlay")
            overlay?.cancel()
            return
        }
        modeHUD.dismiss()
        guard ensurePermission() else { return }
        if delay > 0 {
            isBusy = true
            countdown.start(
                seconds: delay,
                completion: { [weak self] in
                    self?.isBusy = false
                    self?.startCapture(mode, delay: 0, actions: actions)
                },
                cancelled: { [weak self] in
                    self?.isBusy = false
                })
            return
        }
        switch mode {
        case .area: beginOverlay(.annotate, actions: actions)
        case .window: beginOverlay(.pickWindow, actions: actions)
        case .fullscreen: captureFullscreen(actions: actions)
        case .scrolling: beginOverlay(.pickRegion(purpose: .scrolling), actions: actions)
        case .text: beginOverlay(.pickRegion(purpose: .recognizeText), actions: actions)
        case .recording: toggleRecording(.area)
        }
    }

    func showAllInOne() {
        guard !isBusy else { return }
        modeHUD.show { [weak self] mode, delay in
            self?.startCapture(mode, delay: delay)
        }
    }

    func repeatLastCapture(actions: [PostCaptureAction]? = nil) {
        guard let region = settings.lastRegion else {
            startCapture(.area)
            return
        }
        guard !isBusy, ensurePermission() else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let image = try await captureService.captureRegion(region.rect, displayID: region.displayID, showsCursor: false, excludeOwnWindows: true)
                let scale = NSScreen.screens.first { $0.displayID == region.displayID }?.backingScaleFactor ?? 2
                var document = AnnotationDocument(baseImage: image, scale: scale)
                document.sourceApplication = NSWorkspace.shared.frontmostApplication?.localizedName
                deliver(document, actions: actions)
            } catch {
                report(error)
            }
        }
    }

    /// Captures `rect` (CG global coordinates, points) directly — used by the URL scheme.
    func captureRect(_ globalRect: CGRect, actions: [PostCaptureAction]?) {
        guard !isBusy, ensurePermission() else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitRect = ScreenGeometry.appKitRect(fromCG: globalRect, primaryScreenHeight: primaryHeight)
        guard
            let screen = NSScreen.screens.max(by: {
                area($0.frame.intersection(appKitRect)) < area($1.frame.intersection(appKitRect))
            }), area(screen.frame.intersection(appKitRect)) > 0
        else {
            ToastPresenter.shared.show(String(localized: "The requested area is not on any display."), symbol: "exclamationmark.triangle.fill")
            return
        }
        let local = ScreenGeometry.localRect(fromAppKit: appKitRect.intersection(screen.frame), screenFrame: screen.frame)
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let image = try await captureService.captureRegion(local, displayID: screen.displayID, showsCursor: false, excludeOwnWindows: true)
                var document = AnnotationDocument(baseImage: image, scale: screen.backingScaleFactor)
                document.sourceApplication = NSWorkspace.shared.frontmostApplication?.localizedName
                settings.lastRegion = SavedRegion(displayID: screen.displayID, rect: local)
                deliver(document, actions: actions)
            } catch {
                report(error)
            }
        }
    }

    /// Scrolling capture of a fixed area (CG global points) that stops after `duration` seconds — URL scheme.
    func scriptedScrollingCapture(_ globalRect: CGRect, duration: Int, actions: [PostCaptureAction]?) {
        guard !isBusy, ensurePermission() else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKitRect = ScreenGeometry.appKitRect(fromCG: globalRect, primaryScreenHeight: primaryHeight)
        guard
            let screen = NSScreen.screens.max(by: {
                area($0.frame.intersection(appKitRect)) < area($1.frame.intersection(appKitRect))
            }), area(screen.frame.intersection(appKitRect)) > 0
        else {
            ToastPresenter.shared.show(String(localized: "The requested area is not on any display."), symbol: "exclamationmark.triangle.fill")
            return
        }
        let local = ScreenGeometry.localRect(fromAppKit: appKitRect.intersection(screen.frame), screenFrame: screen.frame)
        isBusy = true
        let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName
        let controller = ScrollingCaptureController(
            displayID: screen.displayID, screenFrame: screen.frame, scale: screen.backingScaleFactor, rect: local,
            service: captureService, autoFinishAfter: TimeInterval(duration)
        ) { [weak self] image, scale in
            guard let self else { return }
            self.scrolling = nil
            self.isBusy = false
            guard let image else { return }
            var document = AnnotationDocument(baseImage: image, scale: scale)
            document.sourceApplication = frontmost
            self.deliver(document, actions: actions)
        }
        scrolling = controller
        controller.start()
    }

    private func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }

    /// A privacy-safe description of an overlay result for diagnostics (no image content or window titles).
    private static func describe(_ result: OverlayResult) -> String {
        switch result {
        case .cancelled: "cancelled"
        case .finished(_, let action, let region): "action \(action) on \(Int(region.rect.width))×\(Int(region.rect.height)) pt"
        case .region(_, let rect): "region \(Int(rect.width))×\(Int(rect.height)) pt"
        case .window(let info): "window from \(info.ownerName)"
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: - Overlay flows

    func beginOverlay(_ mode: OverlayMode, actions: [PostCaptureAction]?) {
        isBusy = true
        let started = ContinuousClock.now
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshots = try await captureService.captureAllDisplays(showsCursor: false)
                let windows = WindowList.onScreenWindows()
                let controller = OverlayController(snapshots: snapshots, windows: windows, mode: mode, settings: settings) { [weak self] result in
                    guard let self else { return }
                    self.overlay = nil
                    self.isBusy = false
                    self.handleOverlayResult(result, mode: mode, actions: actions)
                }
                overlay = controller
                controller.show()
                logger.notice("Overlay shown in \(Self.milliseconds(since: started), privacy: .public) ms")
            } catch {
                isBusy = false
                report(error)
            }
        }
    }

    private func handleOverlayResult(_ result: OverlayResult, mode: OverlayMode, actions: [PostCaptureAction]?) {
        logger.notice("Overlay \(String(describing: mode), privacy: .public) finished: \(Self.describe(result), privacy: .public)")
        switch result {
        case .cancelled:
            break
        case .finished(let document, let action, let region):
            settings.lastRegion = region
            finishOverlayCapture(document, action: action, region: region)
        case .region(let snapshot, let rect):
            switch mode {
            case .pickRegion(.recognizeText):
                let pixel = ScreenGeometry.pixelRect(
                    fromLocal: rect, scale: snapshot.scale, imageSize: CGSize(width: snapshot.image.width, height: snapshot.image.height))
                if let cropped = snapshot.image.cropping(to: pixel) { recognizeText(in: cropped) }
            case .pickRegion(.scrolling):
                startScrolling(snapshot: snapshot, rect: rect, actions: actions)
            case .pickRegion(.recording):
                beginRecording(snapshot: snapshot, rect: rect)
            default:
                break
            }
        case .window(let info):
            if mode == .pickRegion(purpose: .recording) {
                beginRecording(window: info)
            } else {
                captureWindow(info, actions: actions)
            }
        }
    }

    private func finishOverlayCapture(_ document: AnnotationDocument, action: OverlayAction, region: SavedRegion) {
        guard let flattened = renderer.renderFlattened(document) else { return }
        let compact = document.croppedToCropRect()
        if settings.playSounds { CaptureSound.play() }
        var savedURL: URL?
        switch action {
        case .copy:
            copy(flattened, scale: document.scale)
        case .save:
            savedURL = save(flattened, document: compact)
        case .copyAndSave:
            PasteboardWriter.write(image: flattened, pointScale: document.scale)
            savedURL = save(flattened, document: compact, toastPrefix: String(localized: "Copied and saved"))
        case .saveAs:
            presentSaveAs(flattened, document: compact)
        case .openEditor:
            openEditor(compact)
        case .pin:
            let frame = NSScreen.screens.first { $0.displayID == region.displayID }.map {
                ScreenGeometry.appKitRect(fromLocal: region.rect, screenFrame: $0.frame)
            }
            PinManager.shared.pin(image: flattened, pointScale: document.scale, at: frame)
        case .recognizeText:
            recognizeText(in: flattened)
        }
        recordHistory(compact, flattened: flattened, savedURL: savedURL)
        if settings.showQuickAccess, [.copy, .save, .copyAndSave].contains(action) {
            showQuickAccess(flattened, document: compact, savedURL: savedURL)
        }
    }

    // MARK: - Instant flows

    private func captureFullscreen(actions: [PostCaptureAction]?) {
        isBusy = true
        let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName
        let started = ContinuousClock.now
        Task {
            defer { isBusy = false }
            do {
                let snapshots = try await captureService.captureAllDisplays(showsCursor: settings.captureCursor)
                logger.notice("Displays captured in \(Self.milliseconds(since: started), privacy: .public) ms")
                let mouseID = NSScreen.underMouseDisplayID
                guard let snapshot = snapshots.first(where: { $0.displayID == mouseID }) ?? snapshots.first else { return }
                var document = AnnotationDocument(baseImage: snapshot.image, scale: snapshot.scale)
                document.sourceApplication = frontmost
                deliver(document, actions: actions)
            } catch {
                report(error)
            }
        }
    }

    private func captureWindow(_ info: WindowInfo, actions: [PostCaptureAction]?) {
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let result = try await captureService.captureWindow(info.id, includeShadow: settings.windowShadow)
                var document = AnnotationDocument(baseImage: result.image, scale: result.scale)
                document.sourceApplication = info.ownerName
                deliver(document, actions: actions)
            } catch {
                report(error)
            }
        }
    }

    private func startScrolling(snapshot: DisplaySnapshot, rect: CGRect, actions: [PostCaptureAction]?) {
        isBusy = true
        let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName
        logger.notice("Scrolling capture started for \(Int(rect.width))×\(Int(rect.height)) pt")
        let controller = ScrollingCaptureController(snapshot: snapshot, rect: rect, service: captureService) { [weak self] image, scale in
            guard let self else { return }
            self.logger.notice("Scrolling capture ended: \(image.map { "\($0.width)×\($0.height) px" } ?? "cancelled", privacy: .public)")
            self.scrolling = nil
            self.isBusy = false
            guard let image else { return }
            var document = AnnotationDocument(baseImage: image, scale: scale)
            document.sourceApplication = frontmost
            self.deliver(document, actions: actions)
        }
        scrolling = controller
        controller.start()
    }

    /// Runs the after-capture actions for captures that skip the annotation overlay.
    func deliver(_ document: AnnotationDocument, actions overrides: [PostCaptureAction]?) {
        let started = ContinuousClock.now
        guard let flattened = renderer.renderFlattened(document) else { return }
        defer { logger.notice("Capture delivered in \(Self.milliseconds(since: started), privacy: .public) ms") }
        if settings.playSounds { CaptureSound.play() }
        let actions = overrides ?? settings.afterCaptureActions
        var savedURL: URL?
        var messages: [String] = []
        if actions.contains(.copy) {
            PasteboardWriter.write(image: flattened, pointScale: document.scale)
            messages.append(String(localized: "Copied to clipboard"))
        }
        if actions.contains(.save) {
            savedURL = save(flattened, document: document, showToast: false)
        }
        if actions.contains(.pin) {
            PinManager.shared.pin(image: flattened, pointScale: document.scale)
        }
        recordHistory(document, flattened: flattened, savedURL: savedURL)
        if actions.contains(.openEditor) {
            openEditor(document)
        } else if settings.showQuickAccess || actions.isEmpty {
            showQuickAccess(flattened, document: document, savedURL: savedURL)
        }
        if let savedURL {
            ToastPresenter.shared.show(
                messages.isEmpty ? String(localized: "Saved") : String(localized: "Copied and saved"), symbol: "square.and.arrow.down.fill",
                detail: savedURL.lastPathComponent)
        } else if let first = messages.first, !settings.showQuickAccess {
            ToastPresenter.shared.show(first, symbol: "doc.on.clipboard.fill")
        }
    }

    // MARK: - Output

    private func copy(_ image: CGImage, scale: CGFloat) {
        PasteboardWriter.write(image: image, pointScale: scale)
        ToastPresenter.shared.show(String(localized: "Copied to clipboard"), symbol: "doc.on.clipboard.fill")
    }

    /// Saves to the configured folder. The file URL is returned immediately; encoding happens in the background.
    @discardableResult
    func save(_ flattened: CGImage, document: AnnotationDocument, showToast: Bool = true, toastPrefix: String? = nil) -> URL? {
        let directory = settings.values.saveDirectoryURL
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            report(error)
            return nil
        }
        var scale = document.scale
        var image = flattened
        if settings.downscaleRetina, scale > 1, let resampled = ImageEncoder.resample(flattened, factor: 1 / scale) {
            image = resampled
            scale = 1
        }
        let format = settings.saveFormat.encodableOrPNG
        let name = FilenameTemplate.render(
            settings.filenameTemplate,
            context: FilenameContext(
                date: document.createdAt,
                applicationName: document.sourceApplication,
                counter: settings.nextSaveCounter(),
                pixelWidth: image.width,
                pixelHeight: image.height
            ))
        let url = FilenameTemplate.uniqueURL(in: directory, baseName: name, fileExtension: format.fileExtension)
        // Reserve the name so a quick second capture does not pick the same one.
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let box = ImageBox(image)
        let quality = settings.jpegQuality
        let pointScale = scale
        let message = toastPrefix ?? String(localized: "Saved")
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try ImageEncoder.write(box.image, to: url, format: format, pointScale: pointScale, quality: quality)
                    return nil
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    return error.localizedDescription
                }
            }.value
            if let failure = result {
                ToastPresenter.shared.show(
                    String(localized: "Could not save the screenshot"), symbol: "exclamationmark.triangle.fill", detail: failure, duration: 4)
            } else if showToast {
                ToastPresenter.shared.show(message, symbol: "square.and.arrow.down.fill", detail: url.lastPathComponent)
            }
        }
        return url
    }

    private func presentSaveAs(_ flattened: CGImage, document: AnnotationDocument) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [settings.saveFormat.encodableOrPNG.utType]
        panel.canCreateDirectories = true
        panel.directoryURL = settings.values.saveDirectoryURL
        panel.nameFieldStringValue = FilenameTemplate.render(
            settings.filenameTemplate,
            context: FilenameContext(
                date: document.createdAt, applicationName: document.sourceApplication, counter: settings.saveCounter,
                pixelWidth: flattened.width, pixelHeight: flattened.height
            ))
        panel.level = .modalPanel
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = (ImageFormat(fileExtension: url.pathExtension) ?? settings.saveFormat).encodableOrPNG
        do {
            try ImageEncoder.write(flattened, to: url, format: format, pointScale: document.scale, quality: settings.jpegQuality)
            ToastPresenter.shared.show(String(localized: "Saved"), symbol: "square.and.arrow.down.fill", detail: url.lastPathComponent)
        } catch {
            report(error)
        }
    }

    private func saveFromPin(_ image: CGImage, scale: CGFloat) {
        save(image, document: AnnotationDocument(baseImage: image, scale: scale))
    }

    private func recordHistory(_ document: AnnotationDocument, flattened: CGImage, savedURL: URL?) {
        guard settings.historyEnabled else { return }
        let item = history.add(document: document, flattened: flattened, savedFileURL: savedURL)
        let box = ImageBox(flattened)
        let languages = settings.ocrLanguages
        Task(priority: .utility) { [weak self] in
            // Indexing uses the fast recognizer: it is good enough for search and keeps the Neural Engine free.
            guard let text = try? await TextRecognizer.recognizeText(in: box.image, languages: languages, fast: true), !text.isEmpty else { return }
            self?.history.setRecognizedText(text, for: item.id)
        }
    }

    private func showQuickAccess(_ flattened: CGImage, document: AnnotationDocument, savedURL: URL?) {
        var fileURL = savedURL
        let scale = document.scale
        QuickAccessManager.shared.show(
            image: flattened, pointScale: scale,
            actions: QuickAccessActions(
                copy: { [weak self] in self?.copy(flattened, scale: scale) },
                save: { [weak self] in
                    guard let self else { return }
                    if let fileURL {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    } else {
                        fileURL = self.save(flattened, document: document)
                    }
                },
                edit: { [weak self] in self?.openEditor(document, fileURL: fileURL) },
                pin: { PinManager.shared.pin(image: flattened, pointScale: scale) },
                fileURL: {
                    if let fileURL, FileManager.default.fileExists(atPath: fileURL.path),
                        (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0
                    {
                        return fileURL
                    }
                    return Self.temporaryFile(for: flattened, scale: scale, document: document)
                }
            ))
    }

    private static func temporaryFile(for image: CGImage, scale: CGFloat, document: AnnotationDocument) -> URL? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshotter", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = FilenameTemplate.render(
            FilenameTemplate.defaultTemplate, context: FilenameContext(date: document.createdAt, applicationName: document.sourceApplication))
        let url = directory.appendingPathComponent(name).appendingPathExtension("png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        do {
            try ImageEncoder.write(image, to: url, format: .png, pointScale: scale)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Text recognition

    func recognizeText(in image: CGImage) {
        let languages = settings.ocrLanguages
        let box = ImageBox(image)
        ToastPresenter.shared.show(String(localized: "Recognizing text…"), symbol: "text.viewfinder", duration: 30)
        Task {
            do {
                async let text = TextRecognizer.recognizeText(in: box.image, languages: languages)
                async let codes = TextRecognizer.detectBarcodes(in: box.image)
                let (recognized, barcodes) = try await (text, (try? codes) ?? [])
                let trimmed = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
                if let code = barcodes.first, trimmed.isEmpty || barcodes.count == 1 && trimmed.count < code.count + 8 {
                    PasteboardWriter.write(text: code)
                    ToastPresenter.shared.show(String(localized: "QR code copied"), symbol: "qrcode", detail: code)
                } else if !trimmed.isEmpty {
                    let combined = barcodes.isEmpty ? trimmed : trimmed + "\n\n" + barcodes.joined(separator: "\n")
                    PasteboardWriter.write(text: combined)
                    ToastPresenter.shared.show(String(localized: "Text copied"), symbol: "text.viewfinder", detail: String(trimmed.prefix(90)))
                } else {
                    ToastPresenter.shared.show(String(localized: "No text found"), symbol: "exclamationmark.magnifyingglass")
                }
            } catch {
                report(error)
            }
        }
    }

    // MARK: - Windows

    func openEditor(_ document: AnnotationDocument, fileURL: URL? = nil, projectURL: URL? = nil, markDirty: Bool = false) {
        let services = EditorServices(
            copy: { [weak self] image, scale in self?.copy(image, scale: scale) },
            save: { [weak self] image, document in self?.save(image, document: document) },
            pin: { image, scale in PinManager.shared.pin(image: image, pointScale: scale) },
            recognizeText: { [weak self] image in self?.recognizeText(in: image) }
        )
        let editor = EditorWindowController(document: document, fileURL: fileURL, projectURL: projectURL, services: services, settings: settings)
        editor.onClose = { [weak self] closed in
            self?.editors.removeAll { $0 === closed }
            DispatchQueue.main.async { self?.updateActivationPolicy() }
        }
        editors.append(editor)
        NSApp.setActivationPolicy(.regular)
        editor.present()
        if markDirty { editor.window?.isDocumentEdited = true }
    }

    func openHistory() {
        if historyWindow == nil {
            historyWindow = HistoryWindowController(
                store: history,
                actions: HistoryActions(
                    copy: { [weak self] item in
                        guard let self else { return }
                        if item.isRecording {
                            if let url = item.savedFileURL { self.copyRecording(url) }
                            return
                        }
                        guard let loaded = self.history.loadImage(for: item.id) else { return }
                        self.copy(loaded.image, scale: loaded.scale)
                    },
                    edit: { [weak self] item in
                        guard let self else { return }
                        if item.isRecording {
                            self.editRecording(item)
                            return
                        }
                        do {
                            self.openEditor(try self.history.loadDocument(for: item.id), fileURL: item.savedFileURL)
                        } catch {
                            self.report(error)
                        }
                    },
                    pin: { [weak self] item in
                        guard let loaded = self?.history.loadImage(for: item.id) else { return }
                        PinManager.shared.pin(image: loaded.image, pointScale: loaded.scale)
                    },
                    copyText: { [weak self] item in
                        guard let self, let loaded = self.history.loadImage(for: item.id) else { return }
                        self.recognizeText(in: loaded.image)
                    },
                    play: { [weak self] item in self?.playRecording(item) }
                ))
        }
        NSApp.setActivationPolicy(.regular)
        historyWindow?.present()
    }

    func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                dependencies: SettingsDependencies(
                    settings: settings,
                    history: ExportHistoryControls(
                        diskUsage: { [weak self] in self?.history.diskUsage() ?? 0 },
                        clear: { [weak self] in self?.history.removeAll() },
                        reveal: { [weak self] in
                            guard let self else { return }
                            NSWorkspace.shared.activateFileViewerSelecting([self.history.directory])
                        }
                    ),
                    updater: updater.settingsIntegration,
                    onAppStateChange: { [weak self] in self?.applyAppStateChange() }
                ))
        }
        NSApp.setActivationPolicy(.regular)
        settingsWindow?.present()
    }

    func showAbout() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSAttributedString(
            string: String(localized: "Fast, private screenshots and annotations.\nOpen source under the MIT License."),
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        )
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    func presentOpenPanel() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, ProjectFile.utType]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else {
            updateActivationPolicy()
            return
        }
        for url in panel.urls { openFile(url) }
    }

    func openFile(_ url: URL) {
        do {
            if url.pathExtension.lowercased() == StudioProject.fileExtension {
                openRecordingEditor(url)
                return
            }
            if Self.isMovie(url) {
                openTrimEditor(url)
                return
            }
            if url.pathExtension.lowercased() == ProjectFile.fileExtension {
                openEditor(try ProjectFile.read(from: url), projectURL: url)
            } else if let loaded = ImageEncoder.load(contentsOf: url) {
                openEditor(AnnotationDocument(baseImage: loaded.image, scale: loaded.scale), fileURL: url)
            } else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
            }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch {
            report(error)
        }
    }

    private func recoverAutosaves() {
        let directory = EditorWindowController.autosaveDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
            !files.isEmpty
        else { return }
        var recovered = 0
        for file in files where file.pathExtension == ProjectFile.fileExtension {
            if let document = try? ProjectFile.read(from: file) {
                openEditor(document, markDirty: true)
                recovered += 1
            }
            try? FileManager.default.removeItem(at: file)
        }
        if recovered > 0 {
            ToastPresenter.shared.show(
                String(localized: "Recovered unsaved screenshots"), symbol: "arrow.counterclockwise.circle.fill",
                detail: String(format: String(localized: "%lld editor windows restored"), recovered))
        }
    }

    // MARK: - URL handling

    func handle(url: URL) {
        if url.isFileURL {
            openFile(url)
            return
        }
        guard let command = URLCommand(url: url) else {
            logger.error("Unsupported URL: \(url.absoluteString, privacy: .public)")
            return
        }
        switch command {
        case .capture(let mode, let delay, let actions, let rect):
            if let rect {
                captureRect(rect, actions: actions)
            } else {
                startCapture(mode, delay: delay, actions: actions)
            }
        case .scrollingCapture(let rect, let duration, let actions):
            scriptedScrollingCapture(rect, duration: duration, actions: actions)
        case .repeatLast(let actions):
            repeatLastCapture(actions: actions)
        case .allInOne:
            showAllInOne()
        case .open(let fileURL):
            openFile(fileURL)
        case .history:
            openHistory()
        case .settings:
            openSettings()
        case .record(let command):
            startRecording(command)
        case .stopRecording:
            recording?.stop()
        case .togglePauseRecording:
            recording?.togglePause()
        case .cancelRecording:
            recording?.cancel()
        }
    }

    // MARK: - Errors

    func report(_ error: Error) {
        logger.error("\(error.localizedDescription, privacy: .public)")
        if let captureError = error as? CaptureError, captureError == .permissionDenied {
            showOnboarding(permissionOnly: true)
            return
        }
        ToastPresenter.shared.show(String(localized: "Something went wrong"), symbol: "exclamationmark.triangle.fill", detail: message(for: error), duration: 4)
    }

    private func message(for error: Error) -> String {
        guard let captureError = error as? CaptureError else { return error.localizedDescription }
        switch captureError {
        case .permissionDenied: return String(localized: "Screen Recording permission is required.")
        case .displayNotFound: return String(localized: "The display is no longer available.")
        case .windowNotFound: return String(localized: "The window is no longer available.")
        case .emptyRegion: return String(localized: "The selected area is empty.")
        case .captureFailed(let reason): return String(format: String(localized: "The screen could not be captured: %@"), reason)
        }
    }
}

extension NSScreen {
    static var underMouseDisplayID: CGDirectDisplayID? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }?.displayID
    }
}
