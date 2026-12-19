import AVFoundation
import AppKit
import CaptureKit
import ExportKit
import RecordingKit
import SettingsKit
import SharedUI
import UniformTypeIdentifiers

/// Screen recording: picking what to record, the recording itself, and what happens with the movie afterwards.
extension AppCoordinator {
    // MARK: - Starting and stopping

    /// Starts a recording, or stops the one in progress (the same shortcut does both).
    func toggleRecording(_ kind: RecordCommand.Target) {
        if let recording {
            if recording.isRecording {
                recording.stop()
            } else if !recording.isFinishing {
                recording.cancel()
            }
            return
        }
        startRecording(RecordCommand(target: kind))
    }

    /// Starts a recording from the menu, a shortcut or `screenshotter://record`.
    func startRecording(_ command: RecordCommand) {
        guard recording == nil else { return }
        if isBusy { overlay?.cancel() }
        guard !isBusy, ensurePermission() else { return }
        // A fixed area or length means a script started it: record at once, without the setup bar.
        let scripted = command.rect != nil || command.duration != nil
        let preferences = command.applied(to: settings.recording)
        let scriptedOptions = scripted ? ScriptedRecording(preferences: preferences, duration: command.duration) : nil
        if !scripted, preferences != settings.recording { settings.recording = preferences }

        if let rect = command.rect {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let appKitRect = ScreenGeometry.appKitRect(fromCG: rect, primaryScreenHeight: primaryHeight)
            guard let screen = NSScreen.screens.max(by: { Self.overlap($0.frame, appKitRect) < Self.overlap($1.frame, appKitRect) }),
                Self.overlap(screen.frame, appKitRect) > 0
            else {
                ToastPresenter.shared.show(String(localized: "The requested area is not on any display."), symbol: "exclamationmark.triangle.fill")
                return
            }
            let clipped = appKitRect.intersection(screen.frame)
            let local = ScreenGeometry.localRect(fromAppKit: clipped, screenFrame: screen.frame)
            presentRecording(
                target: .area(displayID: screen.displayID, rect: local), frame: clipped, screen: screen, name: Self.sizeDescription(clipped.size),
                scripted: scriptedOptions)
            return
        }
        switch command.target {
        case .fullscreen:
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            guard let screen else { return }
            presentRecording(
                target: .display(id: screen.displayID), frame: screen.frame, screen: screen, name: String(localized: "Fullscreen"),
                scripted: scriptedOptions)
        case .area, .window:
            beginOverlay(.pickRegion(purpose: .recording), actions: nil)
        }
    }

    /// The overlay returned an area (a click without dragging selects the whole display).
    func beginRecording(snapshot: DisplaySnapshot, rect: CGRect) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == snapshot.displayID }) else { return }
        let bounds = CGRect(origin: .zero, size: snapshot.pointSize)
        let isWholeDisplay = abs(rect.width - bounds.width) < 1 && abs(rect.height - bounds.height) < 1
        let frame = ScreenGeometry.appKitRect(fromLocal: rect, screenFrame: screen.frame)
        if isWholeDisplay {
            presentRecording(target: .display(id: screen.displayID), frame: screen.frame, screen: screen, name: String(localized: "Fullscreen"))
        } else {
            presentRecording(target: .area(displayID: screen.displayID, rect: rect), frame: frame, screen: screen, name: Self.sizeDescription(rect.size))
        }
    }

    /// The overlay returned a window.
    func beginRecording(window info: WindowInfo) {
        let screen = NSScreen.screens.max { Self.overlap($0.frame, info.frame) < Self.overlap($1.frame, info.frame) } ?? NSScreen.main
        guard let screen else { return }
        presentRecording(target: .window(id: info.id), frame: info.frame, screen: screen, name: info.ownerName)
    }

    private func presentRecording(target: RecordingTarget, frame: CGRect, screen: NSScreen, name: String, scripted: ScriptedRecording? = nil) {
        isBusy = true
        let controller = RecordingController(
            target: target, targetFrame: frame, targetScreen: screen, targetName: name, settings: settings, captureService: captureService,
            scripted: scripted
        ) { [weak self] outcome in
            guard let self else { return }
            self.recording = nil
            self.isBusy = false
            self.menuBar.setRecordingStatus(nil)
            switch outcome {
            case .finished(let result):
                self.deliverRecording(result)
            case .cancelled:
                break
            case .failed(let error):
                self.reportRecording(error)
            }
        }
        controller.onStatusChange = { [weak self] status in self?.menuBar.setRecordingStatus(status) }
        recording = controller
        controller.show()
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let rect = a.intersection(b)
        return rect.isNull ? 0 : rect.width * rect.height
    }

    private static func sizeDescription(_ size: CGSize) -> String {
        String(format: String(localized: "Area · %lld × %lld"), Int(size.width.rounded()), Int(size.height.rounded()))
    }

    private func reportRecording(_ error: Error) {
        if let recordingError = error as? RecordingError, case .permissionDenied(let device) = recordingError {
            ToastPresenter.shared.show(
                String(localized: "Recording needs permission"), symbol: "lock.fill",
                detail: device == "microphone"
                    ? String(localized: "Allow the microphone in System Settings ▸ Privacy & Security ▸ Microphone.")
                    : String(localized: "Allow the camera in System Settings ▸ Privacy & Security ▸ Camera."), duration: 5)
            return
        }
        report(error)
    }

    // MARK: - After recording

    /// Saves a finished recording and offers it in Quick Access, or opens a studio project in the editor.
    func deliverRecording(_ result: RecordingResult) {
        if settings.playSounds { CaptureSound.play() }
        let directory = settings.values.saveDirectoryURL
        let name = FilenameTemplate.render(
            settings.recording.filenameTemplate,
            context: FilenameContext(
                date: result.createdAt, applicationName: result.sourceApplication, counter: settings.nextSaveCounter(), pixelWidth: result.pixelWidth,
                pixelHeight: result.pixelHeight))
        let isStudio = result.mode == .studio
        let destination = FilenameTemplate.uniqueURL(
            in: directory, baseName: name, fileExtension: isStudio ? StudioProject.fileExtension : "mp4")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: result.fileURL, to: destination)
            if !isStudio {
                // An instant movie lives alone in its working folder; a studio project is that folder itself.
                try? FileManager.default.removeItem(at: result.fileURL.deletingLastPathComponent())
            }
        } catch {
            report(error)
            return
        }
        deliveringRecordings += 1
        Task {
            defer { deliveringRecordings -= 1 }
            let poster = await posterFrame(for: destination, studio: isStudio)
            if settings.historyEnabled {
                history.addRecording(
                    fileURL: destination, kind: isStudio ? .studioProject : .video, poster: poster, pixelWidth: result.pixelWidth,
                    pixelHeight: result.pixelHeight, duration: result.duration, createdAt: result.createdAt, sourceApplication: result.sourceApplication)
            }
            if isStudio {
                openRecordingEditor(destination)
                return
            }
            if settings.recording.copyToClipboard { PasteboardWriter.write(fileURL: destination) }
            if settings.showQuickAccess, let poster {
                showRecordingQuickAccess(destination, poster: poster, duration: result.duration)
            } else {
                ToastPresenter.shared.show(String(localized: "Recording saved"), symbol: "film", detail: destination.lastPathComponent)
            }
        }
    }

    private func posterFrame(for url: URL, studio: Bool) async -> CGImage? {
        guard studio else { return await MovieFinalizer.posterFrame(of: url) }
        return await MovieFinalizer.posterFrame(of: url.appendingPathComponent("screen.mov"))
    }

    private func showRecordingQuickAccess(_ url: URL, poster: CGImage, duration: Double) {
        let total = Int(duration.rounded())
        QuickAccessManager.shared.show(
            image: poster, pointScale: 1,
            actions: QuickAccessActions(
                buttons: [
                    QuickAccessButton(title: String(localized: "Copy"), symbol: "doc.on.doc") { [weak self] in self?.copyRecording(url) },
                    QuickAccessButton(title: String(localized: "Show"), symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
                    QuickAccessButton(title: String(localized: "Trim"), symbol: "timeline.selection") { [weak self] in self?.openTrimEditor(url) },
                    QuickAccessButton(title: String(localized: "GIF"), symbol: "photo.stack") { [weak self] in self?.exportGIF(from: url) },
                ],
                open: { NSWorkspace.shared.open(url) },
                fileURL: { FileManager.default.fileExists(atPath: url.path) ? url : nil },
                badge: String(format: "%d:%02d", total / 60, total % 60),
                accessibilityLabel: String(localized: "Recording preview")))
    }

    func copyRecording(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            ToastPresenter.shared.show(String(localized: "The recording file is missing"), symbol: "exclamationmark.triangle.fill")
            return
        }
        PasteboardWriter.write(fileURL: url)
        ToastPresenter.shared.show(String(localized: "Recording copied"), symbol: "doc.on.clipboard.fill", detail: url.lastPathComponent)
    }

    /// Exports a movie as a GIF next to it, with a progress toast.
    func exportGIF(from url: URL) {
        let destination = FilenameTemplate.uniqueURL(
            in: url.deletingLastPathComponent(), baseName: url.deletingPathExtension().lastPathComponent, fileExtension: "gif")
        ToastPresenter.shared.show(String(localized: "Exporting GIF…"), symbol: "photo.stack", duration: 120)
        Task {
            do {
                try await MovieExporter.export(movie: url, options: ExportOptions(format: .gif), to: destination)
                ToastPresenter.shared.show(String(localized: "GIF saved"), symbol: "photo.stack.fill", detail: destination.lastPathComponent)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch is CancellationError {
                ToastPresenter.shared.show(String(localized: "Export cancelled"), symbol: "xmark.circle")
            } catch {
                report(error)
            }
        }
    }

    // MARK: - Recovery

    /// Finishes recordings that were interrupted by a crash or power loss and offers them like new ones.
    func recoverInterruptedRecordings() {
        let base = RecordingController.recordingsDirectory
        let leftovers = RecordingRecovery.leftovers(in: base)
        guard !leftovers.isEmpty else { return }
        Task {
            var recovered = 0
            for directory in leftovers {
                do {
                    let result = try await RecordingRecovery.recover(directory)
                    deliverRecording(result)
                    recovered += 1
                } catch {
                    logger.error("Could not recover a recording: \(error.localizedDescription, privacy: .public)")
                    try? FileManager.default.removeItem(at: directory)
                }
            }
            if recovered > 0 {
                ToastPresenter.shared.show(
                    String(localized: "Recovered an interrupted recording"), symbol: "arrow.counterclockwise.circle.fill",
                    detail: String(localized: "It was saved up to the moment it stopped."), duration: 5)
            }
        }
    }

    // MARK: - Editors

    static func isMovie(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    /// Opens a studio recording project in the recording editor.
    func openRecordingEditor(_ url: URL) {
        if let existing = recordingEditors.first(where: { $0.projectURL == url }) {
            existing.present()
            return
        }
        do {
            let editor = try RecordingEditorWindowController(projectURL: url, settings: settings)
            editor.onClose = { [weak self] closed in
                self?.recordingEditors.removeAll { $0 === closed }
                DispatchQueue.main.async { self?.updateActivationPolicy() }
            }
            editor.onExported = { url in
                ToastPresenter.shared.show(String(localized: "Exported"), symbol: "film", detail: url.lastPathComponent)
            }
            recordingEditors.append(editor)
            NSApp.setActivationPolicy(.regular)
            editor.present()
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch {
            report(error)
        }
    }

    /// Opens a movie in the trim window.
    func openTrimEditor(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            ToastPresenter.shared.show(String(localized: "The recording file is missing"), symbol: "exclamationmark.triangle.fill")
            return
        }
        let editor = MovieTrimWindowController(movieURL: url)
        editor.onClose = { [weak self] closed in
            self?.trimEditors.removeAll { $0 === closed }
            DispatchQueue.main.async { self?.updateActivationPolicy() }
        }
        trimEditors.append(editor)
        NSApp.setActivationPolicy(.regular)
        editor.present()
    }

    /// History actions for recordings.
    func playRecording(_ item: HistoryItem) {
        guard let url = item.savedFileURL, item.fileExists else {
            ToastPresenter.shared.show(String(localized: "The recording file is missing"), symbol: "exclamationmark.triangle.fill")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func editRecording(_ item: HistoryItem) {
        guard let url = item.savedFileURL, item.fileExists else {
            ToastPresenter.shared.show(String(localized: "The recording file is missing"), symbol: "exclamationmark.triangle.fill")
            return
        }
        if item.mediaKind == .studioProject { openRecordingEditor(url) } else { openTrimEditor(url) }
    }
}
