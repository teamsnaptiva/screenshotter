import AVFoundation
import AppKit
import ExportKit
import RecordingKit
import SettingsKit
import SwiftUI

/// Settings ▸ Recording.
struct RecordingPane: View {
    @Bindable var settings: AppSettings
    @State private var microphones: [CaptureDeviceInfo] = []
    @State private var cameras: [CaptureDeviceInfo] = []
    @State private var permissions = PermissionState()

    private var hevcIsHardware: Bool { EncoderSupport.hasHardwareEncoder(for: .hevc) }

    var body: some View {
        Form {
            Section {
                Picker(L("Mode"), selection: $settings.recording.mode) {
                    Text(L("Instant")).tag(RecordingMode.instant)
                    Text(L("Studio")).tag(RecordingMode.studio)
                }
                .pickerStyle(.segmented)
                Text(
                    settings.recording.mode == .instant
                        ? L("The movie is ready the moment you stop. Camera, clicks and keystrokes are recorded as they appear on screen.")
                        : L(
                            "Opens the recording editor when you stop: zooms that follow your clicks, a smooth pointer, a background and the camera — all adjustable before you export."
                        )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Picker(L("Frame rate"), selection: $settings.recording.frameRate) {
                    Text(L("30 fps")).tag(RecordingFrameRate.fps30)
                    Text(L("60 fps")).tag(RecordingFrameRate.fps60)
                }
                Picker(L("Quality"), selection: $settings.recording.quality) {
                    ForEach(RecordingQuality.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(L("Size"), selection: $settings.recording.sizePreset) {
                    ForEach(VideoSizePreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(L("Format"), selection: $settings.recording.codec) {
                    ForEach(VideoCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if settings.recording.codec == .hevc, !hevcIsHardware {
                    Label(L("This Mac has no HEVC hardware encoder, so recordings use H.264."), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L("Recording"))
            } footer: {
                Text(L("Studio recordings keep full detail for zooming; choose the export size in the editor."))
            }

            Section(L("Audio")) {
                Toggle(L("Record system audio"), isOn: $settings.recording.recordsSystemAudio)
                Toggle(L("Record microphone"), isOn: $settings.recording.recordsMicrophone)
                Picker(L("Microphone"), selection: $settings.recording.microphoneID) {
                    Text(L("System Default")).tag(String?.none)
                    ForEach(microphones) { Text($0.name).tag(String?.some($0.id)) }
                }
                .disabled(!settings.recording.recordsMicrophone)
                Button(L("Microphone Modes…")) { CaptureDevices.showMicrophoneModes() }
                    .help(L("Turn on Voice Isolation to reduce background noise"))
            }

            Section(L("Camera")) {
                Toggle(L("Show the camera"), isOn: $settings.recording.recordsCamera)
                Picker(L("Camera"), selection: $settings.recording.cameraID) {
                    Text(L("System Default")).tag(String?.none)
                    ForEach(cameras) { Text($0.name).tag(String?.some($0.id)) }
                }
                Picker(L("Shape"), selection: $settings.recording.cameraStyle.shape) {
                    ForEach(CameraShape.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(L("Size"), selection: $settings.recording.cameraStyle.size) {
                    ForEach(CameraSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(L("Mirror"), isOn: $settings.recording.cameraStyle.mirrored)
                Toggle(L("Border"), isOn: $settings.recording.cameraStyle.showsBorder)
                Toggle(L("Shadow"), isOn: $settings.recording.cameraStyle.showsShadow)
                Button(L("Video Effects…")) { CaptureDevices.showVideoEffects() }
                    .help(L("Center Stage, Portrait and Studio Light"))
            }

            Section {
                Toggle(L("Show the pointer"), isOn: $settings.recording.showsCursor)
                Toggle(L("Show clicks"), isOn: $settings.recording.effects.clickRipples)
                Toggle(L("Highlight the pointer"), isOn: $settings.recording.effects.highlightPointer)
                Toggle(L("Show keystrokes"), isOn: $settings.recording.effects.showKeystrokes)
                Picker(L("Keystrokes"), selection: $settings.recording.effects.keystrokeFilter) {
                    Text(L("Shortcuts only")).tag(KeystrokeFilter.shortcutsOnly)
                    Text(L("All keys")).tag(KeystrokeFilter.allKeys)
                }
                .disabled(!settings.recording.effects.showKeystrokes)
            } header: {
                Text(L("Pointer & Keystrokes"))
            } footer: {
                Text(L("Keystrokes are never shown while you type in a password field."))
            }

            Section(L("Before & After")) {
                Picker(L("Countdown"), selection: $settings.recording.countdownSeconds) {
                    Text(L("None")).tag(0)
                    Text(LF("%lld Seconds", 3)).tag(3)
                    Text(LF("%lld Seconds", 5)).tag(5)
                }
                Toggle(L("Hide desktop icons while recording"), isOn: $settings.recording.hidesDesktopIcons)
                Toggle(L("Copy the movie to the clipboard"), isOn: $settings.recording.copyToClipboard)
                TextField(L("File name"), text: $settings.recording.filenameTemplate)
                Text(
                    LF(
                        "Example: %@",
                        FilenameTemplate.render(settings.recording.filenameTemplate, context: FilenameContext(applicationName: "Safari"))
                            + ".mp4")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section {
                permissionRow(L("Microphone"), status: permissions.microphone, privacyKey: "Privacy_Microphone") {
                    Task {
                        _ = await CaptureDevices.requestAccess(for: .audio)
                        permissions.refresh()
                    }
                }
                permissionRow(L("Camera"), status: permissions.camera, privacyKey: "Privacy_Camera") {
                    Task {
                        _ = await CaptureDevices.requestAccess(for: .video)
                        permissions.refresh()
                    }
                }
                permissionRow(L("Input Monitoring (keystrokes)"), status: permissions.inputMonitoring, privacyKey: "Privacy_ListenEvent") {
                    InputMonitor.requestKeyMonitoring()
                    permissions.refresh()
                }
            } header: {
                Text(L("Permissions"))
            } footer: {
                Text(L("Asked only when a recording needs them. Recordings never leave this Mac."))
            }
        }
        .formStyle(.grouped)
        // The pane is long; keep the settings window laptop-sized and let the form scroll.
        .frame(height: 640)
        .onAppear {
            microphones = CaptureDevices.microphones()
            cameras = CaptureDevices.cameras()
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.refresh() }
    }

    private func permissionRow(_ title: String, status: PermissionState.Status, privacyKey: String, request: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            switch status {
            case .granted:
                Label(L("Allowed"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .notDetermined:
                Button(L("Allow…"), action: request)
            case .denied:
                Button(L("Open System Settings…")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(privacyKey)") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

/// Current permission states shown in the Recording pane.
struct PermissionState {
    enum Status {
        case granted, notDetermined, denied
    }

    var microphone: Status = .notDetermined
    var camera: Status = .notDetermined
    var inputMonitoring: Status = .notDetermined

    mutating func refresh() {
        microphone = Self.status(CaptureDevices.authorization(for: .audio))
        camera = Self.status(CaptureDevices.authorization(for: .video))
        // Input Monitoring has no "not asked yet" state that can be read; the request shows the system prompt once.
        inputMonitoring = InputMonitor.canMonitorKeys ? .granted : .notDetermined
    }

    private static func status(_ status: AVAuthorizationStatus) -> Status {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }
}
