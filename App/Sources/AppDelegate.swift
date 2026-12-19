import AppKit
import ExportKit
import SettingsKit
import SharedUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?
    private var pendingURLs: [URL] = []

    static func main() {
        // Text recognition worker: runs without any UI and exits (see TextRecognizer).
        if CommandLine.arguments.contains(TextRecognizer.workerFlag) {
            exit(TextRecognizer.runWorkerMain(arguments: CommandLine.arguments))
        }
        TextRecognizer.workerExecutable = Bundle.main.executableURL
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = AppCoordinator(settings: .shared)
        self.coordinator = coordinator
        NSApp.mainMenu = MainMenu.build()
        coordinator.start()
        for url in pendingURLs { coordinator.handle(url: url) }
        pendingURLs.removeAll()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { coordinator?.openSettings() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let coordinator { coordinator.handle(url: url) } else { pendingURLs.append(url) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator else { return .terminateNow }
        let waits = coordinator.finishRecordingBeforeQuitting {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return waits ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.prepareForTermination()
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: string) else { return }
        if let coordinator { coordinator.handle(url: url) } else { pendingURLs.append(url) }
    }

    // MARK: - Menu actions routed to the coordinator

    @objc func openSettings(_ sender: Any?) { coordinator?.openSettings() }
    @objc func openImage(_ sender: Any?) { coordinator?.presentOpenPanel() }
    @objc func openHistory(_ sender: Any?) { coordinator?.openHistory() }
    @objc func showAbout(_ sender: Any?) { coordinator?.showAbout() }
    @objc func captureArea(_ sender: Any?) { coordinator?.startCapture(.area) }
}
