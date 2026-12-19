import AppKit
import SettingsKit
import SwiftUI

/// Optional software-update integration shown in the Updates pane.
public struct UpdaterSettings {
    public var automaticallyChecks: () -> Bool
    public var setAutomaticallyChecks: (Bool) -> Void
    public var checkNow: () -> Void
    public var lastCheck: () -> Date?

    public init(
        automaticallyChecks: @escaping () -> Bool, setAutomaticallyChecks: @escaping (Bool) -> Void, checkNow: @escaping () -> Void,
        lastCheck: @escaping () -> Date?
    ) {
        self.automaticallyChecks = automaticallyChecks
        self.setAutomaticallyChecks = setAutomaticallyChecks
        self.checkNow = checkNow
        self.lastCheck = lastCheck
    }
}

/// Dependencies of the settings window.
public struct SettingsDependencies {
    public var settings: AppSettings
    public var history: ExportHistoryControls
    public var updater: UpdaterSettings?
    /// Called after settings that affect app-level state change (Dock icon, appearance, menu bar icon).
    public var onAppStateChange: () -> Void

    public init(settings: AppSettings, history: ExportHistoryControls, updater: UpdaterSettings?, onAppStateChange: @escaping () -> Void) {
        self.settings = settings
        self.history = history
        self.updater = updater
        self.onAppStateChange = onAppStateChange
    }
}

/// History operations exposed to the settings window.
public struct ExportHistoryControls {
    public var diskUsage: () -> Int64
    public var clear: () -> Void
    public var reveal: () -> Void

    public init(diskUsage: @escaping () -> Int64, clear: @escaping () -> Void, reveal: @escaping () -> Void) {
        self.diskUsage = diskUsage
        self.clear = clear
        self.reveal = reveal
    }
}

/// The preferences window, with one toolbar tab per pane.
@MainActor
public final class SettingsWindowController: NSWindowController {
    public init(dependencies: SettingsDependencies) {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = true

        func pane<Content: View>(_ title: String, _ symbol: String, _ view: Content) -> NSTabViewItem {
            let controller = NSHostingController(rootView: view.frame(width: 560).fixedSize(horizontal: false, vertical: true))
            controller.sizingOptions = [.preferredContentSize]
            let item = NSTabViewItem(viewController: controller)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            return item
        }

        let settings = dependencies.settings
        tabs.addTabViewItem(pane(L("General"), "gearshape", GeneralPane(settings: settings, onAppStateChange: dependencies.onAppStateChange)))
        tabs.addTabViewItem(pane(L("Capture"), "camera.viewfinder", CapturePane(settings: settings)))
        tabs.addTabViewItem(pane(L("After Capture"), "square.and.arrow.down.on.square", AfterCapturePane(settings: settings)))
        tabs.addTabViewItem(pane(L("Recording"), "record.circle", RecordingPane(settings: settings)))
        tabs.addTabViewItem(pane(L("Output"), "doc.badge.gearshape", OutputPane(settings: settings)))
        tabs.addTabViewItem(pane(L("Annotations"), "pencil.and.outline", AnnotationsPane(settings: settings)))
        tabs.addTabViewItem(pane(L("History"), "clock.arrow.circlepath", HistoryPane(settings: settings, controls: dependencies.history)))
        if let updater = dependencies.updater {
            tabs.addTabViewItem(pane(L("Updates"), "arrow.triangle.2.circlepath", UpdatesPane(updater: updater)))
        }
        tabs.addTabViewItem(pane(L("Advanced"), "slider.horizontal.3", AdvancedPane(settings: settings, onAppStateChange: dependencies.onAppStateChange)))

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.setFrameAutosaveName("SettingsWindow")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present() {
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
