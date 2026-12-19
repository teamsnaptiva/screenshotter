import AnnotationKit
import AppKit
import ExportKit
import KeyboardShortcuts
import ServiceManagement
import SettingsKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - General

struct GeneralPane: View {
    @Bindable var settings: AppSettings
    var onAppStateChange: () -> Void
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle(L("Open at login"), isOn: Binding(get: { launchAtLogin }, set: { enabled in setLaunchAtLogin(enabled) }))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                if SMAppService.mainApp.status == .requiresApproval {
                    Button(L("Approve in System Settings…")) { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle(L("Show icon in the Dock"), isOn: $settings.showDockIcon)
                    .onChange(of: settings.showDockIcon) { onAppStateChange() }
                Toggle(L("Play capture sound"), isOn: $settings.playSounds)
            }
            Section {
                Picker(L("Appearance"), selection: $settings.appearance) {
                    Text(L("System")).tag(AppearanceMode.system)
                    Text(L("Light")).tag(AppearanceMode.light)
                    Text(L("Dark")).tag(AppearanceMode.dark)
                }
                .onChange(of: settings.appearance) { onAppStateChange() }
                Picker(L("Menu bar icon"), selection: $settings.menuBarIcon) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Label {
                            Text(style.title)
                        } icon: {
                            Image(systemName: style.symbolName)
                        }
                        .tag(style)
                    }
                }
                .onChange(of: settings.menuBarIcon) { onAppStateChange() }
                Picker(L("Toolbar size"), selection: $settings.toolbarSize) {
                    Text(L("Compact")).tag(ToolbarSize.compact)
                    Text(L("Regular")).tag(ToolbarSize.regular)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

extension MenuBarIconStyle {
    var title: String {
        switch self {
        case .viewfinder: L("Viewfinder")
        case .camera: L("Camera")
        case .crop: L("Crop")
        case .scissors: L("Scissors")
        }
    }
}

// MARK: - Capture

struct CapturePane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section(L("Keyboard Shortcuts")) {
                ForEach(KeyboardShortcuts.Name.allCaptureShortcuts, id: \.rawValue) { name in
                    KeyboardShortcuts.Recorder(name.title, name: name)
                }
            }
            Section(L("Selection")) {
                Toggle(L("Highlight windows while selecting an area"), isOn: $settings.highlightWindowsInAreaMode)
                Toggle(L("Show magnifier"), isOn: $settings.showMagnifier)
                Toggle(L("Show crosshair guides"), isOn: $settings.showCrosshairGuides)
                LabeledContent(L("Dim outside the selection")) {
                    Slider(value: $settings.dimOpacity, in: 0...0.8)
                        .frame(width: 180)
                }
            }
            Section(L("Window & Fullscreen")) {
                Toggle(L("Include window shadow"), isOn: $settings.windowShadow)
                Toggle(L("Include the mouse pointer in fullscreen captures"), isOn: $settings.captureCursor)
            }
        }
        .formStyle(.grouped)
    }
}

extension KeyboardShortcuts.Name {
    var title: String {
        switch self {
        case .captureArea: L("Capture area")
        case .captureWindow: L("Capture window")
        case .captureFullscreen: L("Capture fullscreen")
        case .captureScrolling: L("Scrolling capture")
        case .captureText: L("Capture text (OCR)")
        case .repeatLastCapture: L("Repeat last capture")
        case .recordScreen: L("Record screen (area or window)")
        case .recordFullscreen: L("Record fullscreen")
        case .allInOne: L("All-in-one capture menu")
        case .openHistory: L("Open capture history")
        default: rawValue
        }
    }
}

// MARK: - After capture

struct AfterCapturePane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker(L("Return key in the capture overlay"), selection: $settings.overlayEnterAction) {
                    ForEach(OverlayEnterAction.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text(L("⌘C copies, ⌘S saves, ⌘E opens the editor and ⌘P pins — regardless of this setting."))
            }
            Section {
                ForEach(PostCaptureAction.allCases) { action in
                    Toggle(
                        action.title,
                        isOn: Binding(
                            get: { settings.afterCaptureActions.contains(action) },
                            set: { enabled in
                                var actions = settings.afterCaptureActions.filter { $0 != action }
                                if enabled { actions.append(action) }
                                settings.afterCaptureActions = PostCaptureAction.allCases.filter { actions.contains($0) }
                            }
                        ))
                }
            } header: {
                Text(L("Window, fullscreen and scrolling captures"))
            } footer: {
                Text(L("These run automatically when a capture does not show the annotation overlay."))
            }
            Section(L("Quick Access Thumbnail")) {
                Toggle(L("Show a thumbnail after capturing"), isOn: $settings.showQuickAccess)
                Picker(L("Position"), selection: $settings.quickAccessPosition) {
                    Text(L("Bottom left")).tag(QuickAccessPosition.bottomLeft)
                    Text(L("Bottom right")).tag(QuickAccessPosition.bottomRight)
                }
                .disabled(!settings.showQuickAccess)
                Picker(L("Hide automatically"), selection: $settings.quickAccessAutoDismiss) {
                    Text(L("After 3 seconds")).tag(3.0)
                    Text(L("After 6 seconds")).tag(6.0)
                    Text(L("After 10 seconds")).tag(10.0)
                    Text(L("Never")).tag(0.0)
                }
                .disabled(!settings.showQuickAccess)
            }
        }
        .formStyle(.grouped)
    }
}

extension OverlayEnterAction {
    var title: String {
        switch self {
        case .copy: L("Copy to clipboard")
        case .save: L("Save to folder")
        case .copyAndSave: L("Copy and save")
        case .openEditor: L("Open in editor")
        case .pin: L("Pin to screen")
        }
    }
}

extension PostCaptureAction {
    var title: String {
        switch self {
        case .copy: L("Copy to clipboard")
        case .save: L("Save to folder")
        case .openEditor: L("Open in editor")
        case .pin: L("Pin to screen")
        }
    }
}

// MARK: - Output

struct OutputPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                LabeledContent(L("Save to")) {
                    HStack {
                        Text(settings.values.saveDirectoryURL.abbreviatedPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button(L("Choose…"), action: chooseFolder)
                    }
                }
                Picker(L("Format"), selection: $settings.saveFormat) {
                    ForEach(ImageFormat.encodableCases) { Text($0.localizedDescription).tag($0) }
                }
                if settings.saveFormat.supportsQuality {
                    LabeledContent(L("Quality")) {
                        HStack {
                            Slider(value: $settings.jpegQuality, in: 0.3...1).frame(width: 180)
                            Text("\(Int(settings.jpegQuality * 100))%").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle(L("Save Retina captures at standard resolution (1×)"), isOn: $settings.downscaleRetina)
            }
            Section {
                TextField(L("File name"), text: $settings.filenameTemplate)
                HStack(spacing: 6) {
                    ForEach(["{date}", "{time}", "{app}", "{counter}", "{width}", "{height}"], id: \.self) { token in
                        Button(token) {
                            settings.filenameTemplate += (settings.filenameTemplate.hasSuffix(" ") || settings.filenameTemplate.isEmpty ? "" : " ") + token
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                LabeledContent(L("Preview")) {
                    Text(preview).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            } header: {
                Text(L("File Name"))
            }
        }
        .formStyle(.grouped)
    }

    private var preview: String {
        FilenameTemplate.render(
            settings.filenameTemplate, context: FilenameContext(applicationName: "Safari", counter: settings.saveCounter, pixelWidth: 2880, pixelHeight: 1800))
            + "." + settings.saveFormat.fileExtension
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.values.saveDirectoryURL
        panel.prompt = L("Choose")
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveDirectoryPath = url.path
        }
    }
}

extension URL {
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

// MARK: - Annotations

struct AnnotationsPane: View {
    @Bindable var settings: AppSettings
    @State private var languages: [String] = []

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    ForEach(Array(settings.palette.enumerated()), id: \.offset) { index, color in
                        ColorPicker(
                            "",
                            selection: Binding(
                                get: { Color(nsColor: color.nsColor) },
                                set: { value in
                                    var palette = settings.palette
                                    palette[index] = RGBAColor(nsColor: NSColor(value))
                                    settings.palette = palette
                                }
                            ), supportsOpacity: false
                        )
                        .labelsHidden()
                    }
                    Spacer()
                    Button(L("Reset")) { settings.palette = RGBAColor.defaultPalette }
                        .controlSize(.small)
                }
                Button(L("Reset tool styles to defaults")) { settings.toolStyles = [:] }
            } header: {
                Text(L("Color Palette"))
            } footer: {
                Text(L("Each tool remembers the color, size and style you used last."))
            }
            Section {
                List {
                    ForEach($settings.toolbar) { $entry in
                        HStack {
                            Image(systemName: entry.tool.symbolName).frame(width: 20)
                            Text(entry.tool.title)
                            Text(String(entry.tool.keyEquivalent).uppercased())
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.4)))
                            Spacer()
                            Toggle("", isOn: $entry.isVisible)
                                .labelsHidden()
                                .disabled(entry.tool == .select)
                        }
                    }
                    .onMove { source, destination in settings.toolbar.move(fromOffsets: source, toOffset: destination) }
                }
                .frame(height: 230)
                Button(L("Restore default toolbar")) { settings.toolbar = AnnotationTool.defaultToolbar.map { ToolbarEntry(tool: $0) } }
                    .controlSize(.small)
            } header: {
                Text(L("Toolbar"))
            } footer: {
                Text(L("Drag to reorder. Hidden tools stay available from their keyboard shortcut."))
            }
            Section(L("Text Recognition")) {
                Picker(
                    L("Language"),
                    selection: Binding(
                        get: { settings.ocrLanguages.first ?? "" },
                        set: { settings.ocrLanguages = $0.isEmpty ? [] : [$0] }
                    )
                ) {
                    Text(L("Automatic")).tag("")
                    ForEach(languages, id: \.self) { code in
                        Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { languages = TextRecognizer.supportedLanguages() }
    }
}

// MARK: - History

struct HistoryPane: View {
    @Bindable var settings: AppSettings
    var controls: ExportHistoryControls
    @State private var usage: Int64 = 0
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Toggle(L("Keep a history of captures"), isOn: $settings.historyEnabled)
                Picker(L("Keep at most"), selection: $settings.historyLimit) {
                    Text(LF("%lld captures", 50)).tag(50)
                    Text(LF("%lld captures", 200)).tag(200)
                    Text(LF("%lld captures", 500)).tag(500)
                    Text(LF("%lld captures", 2000)).tag(2000)
                    Text(L("Unlimited")).tag(0)
                }
                .disabled(!settings.historyEnabled)
                Picker(L("Delete captures older than"), selection: $settings.historyMaxAgeDays) {
                    Text(L("Never")).tag(0)
                    Text(LF("%lld days", 7)).tag(7)
                    Text(LF("%lld days", 30)).tag(30)
                    Text(LF("%lld days", 90)).tag(90)
                }
                .disabled(!settings.historyEnabled)
            } footer: {
                Text(L("History never leaves this Mac."))
            }
            Section {
                LabeledContent(L("Disk usage"), value: ByteCountFormatter.string(fromByteCount: usage, countStyle: .file))
                HStack {
                    Button(L("Show in Finder")) { controls.reveal() }
                    Spacer()
                    Button(L("Clear History…"), role: .destructive) { confirmClear = true }
                }
            }
        }
        .formStyle(.grouped)
        .task { usage = controls.diskUsage() }
        .confirmationDialog(L("Clear the entire capture history?"), isPresented: $confirmClear) {
            Button(L("Clear History"), role: .destructive) {
                controls.clear()
                usage = controls.diskUsage()
            }
        }
    }
}

// MARK: - Updates

struct UpdatesPane: View {
    var updater: UpdaterSettings
    @State private var automatic = false

    var body: some View {
        Form {
            Section {
                Toggle(
                    L("Check for updates automatically"),
                    isOn: Binding(
                        get: { automatic },
                        set: {
                            automatic = $0; updater.setAutomaticallyChecks($0)
                        }))
                HStack {
                    if let last = updater.lastCheck() {
                        Text(LF("Last checked %@", last.formatted(date: .abbreviated, time: .shortened)))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Check Now")) { updater.checkNow() }
                }
            } footer: {
                Text(L("Update checks are the only network requests the app makes. No personal data is sent."))
            }
        }
        .formStyle(.grouped)
        .onAppear { automatic = updater.automaticallyChecks() }
    }
}

// MARK: - Advanced

struct AdvancedPane: View {
    var settings: AppSettings
    var onAppStateChange: () -> Void
    @State private var message: String?
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Button(L("Export Settings…"), action: exportSettings)
                    Button(L("Import Settings…"), action: importSettings)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text(L("Settings"))
            }
            Section {
                Button(L("Reset All Settings…"), role: .destructive) { confirmReset = true }
                Button(L("Reset Keyboard Shortcuts")) { KeyboardShortcuts.reset(KeyboardShortcuts.Name.allCaptureShortcuts) }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L("Reset all settings to their defaults?"), isPresented: $confirmReset) {
            Button(L("Reset"), role: .destructive) {
                settings.resetToDefaults()
                onAppStateChange()
                message = L("All settings were reset.")
            }
        }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Screenshotter Settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try settings.exportJSON().write(to: url, options: .atomic)
            message = LF("Exported to %@", url.lastPathComponent)
        } catch {
            message = error.localizedDescription
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try settings.importJSON(Data(contentsOf: url))
            onAppStateChange()
            message = L("Settings imported.")
        } catch {
            message = LF("Could not import settings: %@", error.localizedDescription)
        }
    }
}
