import AnnotationKit
import AppKit
import RecordingKit
import SwiftUI

/// Settings of the recording editor: zoom, background and frame, camera, pointer, keystrokes and audio.
struct RecordingInspector: View {
    @Bindable var model: RecordingEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                zoomSection
                Divider()
                backgroundSection
                if model.hasCamera {
                    Divider()
                    cameraSection
                }
                Divider()
                pointerSection
                if model.hasKeystrokes {
                    Divider()
                    Toggle(L("Show keystrokes"), isOn: $model.edit.showsKeystrokes)
                }
                if model.hasSystemAudio || model.hasMicrophone {
                    Divider()
                    audioSection
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.headline)
    }

    private func slider(_ title: String, value: Binding<CGFloat>, in range: ClosedRange<CGFloat>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: format, value.wrappedValue)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .accessibilityLabel(title)
        }
    }

    // MARK: - Zoom

    private var zoomSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(L("Zoom"))
            if let zoom = model.selectedZoom {
                slider(
                    L("Magnification"),
                    value: Binding(get: { zoom.scale }, set: { value in model.updateZoom(zoom.id) { $0.scale = value } }), in: 1.1...4,
                    format: "%.1f×")
                Picker(
                    L("Focus"),
                    selection: Binding(
                        get: { zoom.focus == nil },
                        set: { follows in
                            model.updateZoom(zoom.id) { segment in
                                segment.focus = follows ? nil : model.cursorPositionForFocus(at: segment.start)
                            }
                        })
                ) {
                    Text(L("Follow the pointer")).tag(true)
                    Text(L("Stay where it starts")).tag(false)
                }
                .pickerStyle(.radioGroup)
                Button(L("Delete Zoom"), role: .destructive) { model.deleteSelectedZoom() }
            } else {
                Text(L("Select a zoom on the timeline to change it."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(L("Add Zoom")) { model.addZoom() }
                Button(L("Suggest Zooms")) { model.suggestZooms() }
                    .help(L("Replace the zooms with suggestions from your clicks and typing"))
            }
            .controlSize(.small)
        }
    }

    // MARK: - Background

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                header(L("Background"))
                Spacer()
                Toggle("", isOn: $model.edit.frame.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(L("Show background"))
            }
            Group {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 5), spacing: 6) {
                    ForEach(BeautifyPreset.all) { preset in
                        Button {
                            model.edit.frame.background = preset.background
                        } label: {
                            BackgroundSwatch(background: preset.background)
                                .frame(width: 48, height: 32)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(Color.accentColor, lineWidth: model.edit.frame.background == preset.background ? 2.5 : 0))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.id)
                    }
                }
                slider(L("Padding"), value: $model.edit.frame.padding, in: 0...200, format: "%.0f")
                slider(L("Corner radius"), value: $model.edit.frame.cornerRadius, in: 0...40, format: "%.0f")
                slider(L("Shadow"), value: $model.edit.frame.shadowRadius, in: 0...80, format: "%.0f")
                Picker(L("Aspect ratio"), selection: $model.edit.frame.aspect) {
                    ForEach(BeautifyAspect.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            .disabled(!model.edit.frame.isEnabled)
            .opacity(model.edit.frame.isEnabled ? 1 : 0.5)
        }
    }

    // MARK: - Camera

    private var cameraSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                header(L("Camera"))
                Spacer()
                Toggle("", isOn: $model.edit.camera.isVisible)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(L("Show camera"))
            }
            Group {
                Picker(L("Shape"), selection: $model.edit.camera.style.shape) {
                    ForEach(CameraShape.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                }
                if model.edit.camera.style.shape == .roundedRectangle {
                    slider(L("Rounding"), value: $model.edit.camera.style.cornerFraction, in: 0.05...0.5, format: "%.2f")
                }
                Picker(L("Size"), selection: $model.edit.camera.style.size) {
                    ForEach(CameraSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(L("Position"), selection: $model.edit.camera.corner) {
                    Text(L("Bottom right")).tag(CameraCorner.bottomRight)
                    Text(L("Bottom left")).tag(CameraCorner.bottomLeft)
                    Text(L("Top right")).tag(CameraCorner.topRight)
                    Text(L("Top left")).tag(CameraCorner.topLeft)
                }
                Toggle(L("Mirror"), isOn: $model.edit.camera.style.mirrored)
                Toggle(L("Border"), isOn: $model.edit.camera.style.showsBorder)
                Toggle(L("Shadow"), isOn: $model.edit.camera.style.showsShadow)
            }
            .disabled(!model.edit.camera.isVisible)
            .opacity(model.edit.camera.isVisible ? 1 : 0.5)
        }
    }

    // MARK: - Pointer

    private var pointerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                header(L("Pointer"))
                Spacer()
                Toggle("", isOn: $model.edit.cursor.isVisible)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(L("Show pointer"))
            }
            Group {
                slider(L("Size"), value: $model.edit.cursor.scale, in: 0.8...3, format: "%.1f×")
                slider(L("Smoothing"), value: $model.edit.cursor.smoothing, in: 0...1, format: "%.2f")
                Toggle(L("Hide when not moving"), isOn: $model.edit.cursor.hidesWhenIdle)
            }
            .disabled(!model.edit.cursor.isVisible)
            .opacity(model.edit.cursor.isVisible ? 1 : 0.5)
            Toggle(L("Show clicks"), isOn: $model.edit.cursor.clickRipples)
            Toggle(L("Highlight the pointer"), isOn: $model.edit.cursor.highlight)
        }
    }

    // MARK: - Audio

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(L("Audio"))
            if model.hasMicrophone {
                volume(L("Microphone"), value: $model.edit.microphoneVolume)
            }
            if model.hasSystemAudio {
                volume(L("System audio"), value: $model.edit.systemVolume)
            }
        }
    }

    private func volume(_ title: String, value: Binding<Float>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: "\(Int((value.wrappedValue * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: 0...2)
                .accessibilityLabel(title)
        }
    }
}

extension RecordingEditorModel {
    /// The pointer position at `time`, used to pin a zoom's focus.
    func cursorPositionForFocus(at time: Double) -> CGPoint {
        CursorTrack(events: project.events, duration: duration, smoothing: edit.cursor.smoothing).focusPosition(at: time)
    }
}
