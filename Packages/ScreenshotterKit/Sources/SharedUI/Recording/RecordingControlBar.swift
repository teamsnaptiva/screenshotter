import AVFoundation
import RecordingKit
import SettingsKit
import SwiftUI

/// State shown by the recording control bar.
@MainActor
@Observable
final class RecordingControlModel {
    enum Phase: Equatable {
        /// Choosing options before recording.
        case setup
        case countdown(Int)
        case recording
        case paused
        /// Writing the finished movie (0…1).
        case finishing(Double)
    }

    var phase: Phase = .setup
    var elapsed: TimeInterval = 0
    var microphoneLevel: Float = 0
    var microphoneMuted = false
    var cameraHidden = false
    var hasMicrophone = false
    var hasCamera = false
    /// Short description of what is recorded, such as "Area · 1280 × 720".
    var targetDescription = ""
    var microphones: [CaptureDeviceInfo] = []
    var cameras: [CaptureDeviceInfo] = []
    /// Window recordings and Studio mode cannot show live effects in the movie.
    var effectsAvailable = true
    var maximumDuration: TimeInterval?

    var isActive: Bool {
        switch phase {
        case .recording, .paused: true
        default: false
        }
    }
}

/// Callbacks of the control bar.
struct RecordingControlActions {
    var start: () -> Void
    var stop: () -> Void
    var togglePause: () -> Void
    var restart: () -> Void
    var discard: () -> Void
    var toggleMute: () -> Void
    var toggleCameraVisibility: () -> Void
    var preferencesChanged: () -> Void
    var showMicrophoneModes: () -> Void
    var showVideoEffects: () -> Void
}

/// The floating bar shown next to the recorded area: options before recording, then timer and controls.
struct RecordingControlBar: View {
    var model: RecordingControlModel
    @Bindable var settings: AppSettings
    var actions: RecordingControlActions

    var body: some View {
        Group {
            switch model.phase {
            case .setup:
                setupBar
            case .countdown(let value):
                countdownBar(value)
            case .recording, .paused:
                recordingBar
            case .finishing(let progress):
                finishingBar(progress)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .background(HUDBackground(cornerRadius: 14))
        .padding(12)
        .animation(.snappy(duration: 0.2), value: model.phase)
    }

    // MARK: - Setup

    private var preferences: Binding<RecordingPreferences> {
        Binding(
            get: { settings.recording },
            set: { value in
                settings.recording = value
                actions.preferencesChanged()
            })
    }

    private var setupBar: some View {
        HStack(spacing: 6) {
            Label(model.targetDescription, systemImage: "record.circle")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .lineLimit(1)
            divider
            deviceToggle(
                isOn: preferences.recordsMicrophone, onSymbol: "mic.fill", offSymbol: "mic.slash", help: L("Microphone"),
                devices: model.microphones, selection: preferences.microphoneID, extraTitle: L("Microphone Modes…"),
                extraAction: actions.showMicrophoneModes)
            ToolbarIconButton(
                symbol: settings.recording.recordsSystemAudio ? "speaker.wave.2.fill" : "speaker.slash",
                help: settings.recording.recordsSystemAudio ? L("System audio on") : L("System audio off"),
                isSelected: settings.recording.recordsSystemAudio, size: 30, iconSize: 14
            ) {
                preferences.wrappedValue.recordsSystemAudio.toggle()
            }
            deviceToggle(
                isOn: preferences.recordsCamera, onSymbol: "video.fill", offSymbol: "video.slash", help: L("Camera"), devices: model.cameras,
                selection: preferences.cameraID, extraTitle: L("Video Effects…"), extraAction: actions.showVideoEffects)
            if settings.recording.recordsCamera {
                cameraStyleMenu
            }
            effectsMenu
            divider
            Picker(L("Mode"), selection: preferences.mode) {
                Text(L("Instant")).tag(RecordingMode.instant)
                Text(L("Studio")).tag(RecordingMode.studio)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(L("Instant: the movie is ready when you stop. Studio: edit zoom, camera and pointer afterwards."))
            optionsMenu
            divider
            Button(action: actions.start) {
                Label(L("Record"), systemImage: "record.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .keyboardShortcut(.defaultAction)
            .help(L("Start recording (Return)"))
            ToolbarIconButton(symbol: "xmark", help: L("Cancel (Esc)"), size: 28, iconSize: 12, action: actions.discard)
        }
    }

    private func deviceToggle(
        isOn: Binding<Bool>, onSymbol: String, offSymbol: String, help: String, devices: [CaptureDeviceInfo], selection: Binding<String?>,
        extraTitle: String, extraAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            ToolbarIconButton(symbol: isOn.wrappedValue ? onSymbol : offSymbol, help: help, isSelected: isOn.wrappedValue, size: 30, iconSize: 14) {
                isOn.wrappedValue.toggle()
            }
            Menu {
                Picker(help, selection: selection) {
                    Text(L("System Default")).tag(String?.none)
                    ForEach(devices) { device in
                        Text(device.name).tag(String?.some(device.id))
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button(extraTitle, action: extraAction)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 12, height: 30)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(LF("Choose %@", help))
        }
    }

    private var cameraStyleMenu: some View {
        Menu {
            Picker(L("Shape"), selection: preferences.cameraStyle.shape) {
                ForEach(CameraShape.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
            }
            .pickerStyle(.inline)
            Picker(L("Size"), selection: preferences.cameraStyle.size) {
                ForEach(CameraSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Toggle(L("Mirror"), isOn: preferences.cameraStyle.mirrored)
            Toggle(L("Border"), isOn: preferences.cameraStyle.showsBorder)
            Toggle(L("Shadow"), isOn: preferences.cameraStyle.showsShadow)
        } label: {
            Image(systemName: settings.recording.cameraStyle.shape.symbolName)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Camera bubble style"))
    }

    private var effectsMenu: some View {
        let effects = settings.recording.effects
        let active = effects.clickRipples || effects.highlightPointer || effects.showKeystrokes
        return Menu {
            Toggle(L("Show clicks"), isOn: preferences.effects.clickRipples)
            Toggle(L("Highlight the pointer"), isOn: preferences.effects.highlightPointer)
            Toggle(L("Show keystrokes"), isOn: preferences.effects.showKeystrokes)
            if effects.showKeystrokes {
                Picker(L("Keystrokes"), selection: preferences.effects.keystrokeFilter) {
                    Text(L("Shortcuts only")).tag(KeystrokeFilter.shortcutsOnly)
                    Text(L("All keys")).tag(KeystrokeFilter.allKeys)
                }
                .pickerStyle(.inline)
            }
            Divider()
            Toggle(L("Show the pointer"), isOn: preferences.showsCursor)
        } label: {
            Image(systemName: active ? "cursorarrow.click.2" : "cursorarrow")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Pointer and keystroke effects"))
    }

    private var optionsMenu: some View {
        Menu {
            Picker(L("Frame rate"), selection: preferences.frameRate) {
                Text(L("30 fps")).tag(RecordingFrameRate.fps30)
                Text(L("60 fps")).tag(RecordingFrameRate.fps60)
            }
            Picker(L("Quality"), selection: preferences.quality) {
                ForEach(RecordingQuality.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("Size"), selection: preferences.sizePreset) {
                ForEach(VideoSizePreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("Format"), selection: preferences.codec) {
                ForEach(VideoCodec.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Divider()
            Toggle(L("Hide desktop icons"), isOn: preferences.hidesDesktopIcons)
            Picker(L("Countdown"), selection: preferences.countdownSeconds) {
                Text(L("None")).tag(0)
                Text(LF("%lld Seconds", 3)).tag(3)
                Text(LF("%lld Seconds", 5)).tag(5)
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Recording options"))
    }

    // MARK: - Countdown

    private func countdownBar(_ value: Int) -> some View {
        HStack(spacing: 10) {
            Text(LF("Recording in %lld…", value))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
            Button(L("Cancel"), action: actions.discard)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 6)
    }

    // MARK: - Recording

    private var recordingBar: some View {
        HStack(spacing: 6) {
            Button(action: actions.stop) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.white)
                        .frame(width: 10, height: 10)
                    Text(Self.format(model.elapsed))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(model.phase == .paused ? Color.orange : Color.red))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(L("Stop recording"))
            .accessibilityLabel(LF("Stop recording, %@ recorded", Self.format(model.elapsed)))
            if let maximum = model.maximumDuration {
                Text(LF("of %@", Self.format(maximum)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ToolbarIconButton(
                symbol: model.phase == .paused ? "play.fill" : "pause.fill", help: model.phase == .paused ? L("Resume") : L("Pause"), size: 30,
                iconSize: 13, action: actions.togglePause)
            if model.hasMicrophone {
                Button(action: actions.toggleMute) {
                    HStack(spacing: 4) {
                        Image(systemName: model.microphoneMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(model.microphoneMuted ? Color.red : Color.primary)
                        LevelMeter(level: model.microphoneMuted ? 0 : model.microphoneLevel)
                    }
                    .frame(height: 30)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.microphoneMuted ? L("Unmute microphone") : L("Mute microphone"))
                .accessibilityLabel(model.microphoneMuted ? L("Unmute microphone") : L("Mute microphone"))
            }
            if model.hasCamera {
                ToolbarIconButton(
                    symbol: model.cameraHidden ? "video.slash.fill" : "video.fill", help: model.cameraHidden ? L("Show camera") : L("Hide camera"),
                    size: 30, iconSize: 13, action: actions.toggleCameraVisibility)
            }
            divider
            ToolbarIconButton(symbol: "arrow.counterclockwise", help: L("Restart recording"), size: 30, iconSize: 13, action: actions.restart)
            ToolbarIconButton(symbol: "trash", help: L("Discard recording"), size: 30, iconSize: 13, tint: .red, action: actions.discard)
        }
    }

    private func finishingBar(_ progress: Double) -> some View {
        HStack(spacing: 10) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .frame(width: 140)
            Text(L("Saving recording…"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .frame(height: 30)
    }

    private var divider: some View {
        Divider().frame(height: 20).padding(.horizontal, 2)
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

/// A compact five-bar input level meter.
private struct LevelMeter: View {
    var level: Float

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<5, id: \.self) { index in
                let threshold = Float(index) / 5
                RoundedRectangle(cornerRadius: 1)
                    .fill(level > threshold ? (index >= 4 ? Color.red : Color.green) : Color.primary.opacity(0.2))
                    .frame(width: 3, height: CGFloat(5 + index * 3))
            }
        }
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

// MARK: - Titles

extension RecordingQuality {
    var title: String {
        switch self {
        case .standard: L("Standard — smaller files")
        case .high: L("High")
        case .maximum: L("Maximum — largest files")
        }
    }
}

extension VideoSizePreset {
    var title: String {
        switch self {
        case .native: L("Native (Retina)")
        case .uhd2160: L("4K (2160p)")
        case .qhd1440: L("1440p")
        case .fhd1080: L("1080p")
        case .hd720: L("720p")
        }
    }
}

extension VideoCodec {
    var title: String {
        switch self {
        case .h264: L("H.264 — plays everywhere")
        case .hevc: L("HEVC — smaller files")
        }
    }
}

extension CameraShape {
    var title: String {
        switch self {
        case .circle: L("Circle")
        case .roundedRectangle: L("Rounded Square")
        case .square: L("Square")
        }
    }

    var symbolName: String {
        switch self {
        case .circle: "circle"
        case .roundedRectangle: "app"
        case .square: "square"
        }
    }
}

extension CameraSize {
    var title: String {
        switch self {
        case .small: L("Small")
        case .medium: L("Medium")
        case .large: L("Large")
        }
    }
}
