import AnnotationKit
import AppKit
import RecordingKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings of the recording editor in collapsible sections, with the selected timeline block's settings on top.
struct RecordingInspector: View {
    @Bindable var model: RecordingEditorModel
    @State private var isNamingStyle = false
    @State private var styleName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                stylesBar
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                Divider()
                if model.selectedItem != nil {
                    SelectionPanel(model: model)
                        .padding(16)
                        .background(Color.accentColor.opacity(0.06))
                    Divider()
                }
                InspectorSection(id: "zoom", title: L("Zoom"), symbol: "plus.magnifyingglass") { zoomSection }
                InspectorSection(id: "background", title: L("Background"), symbol: "photo", isOn: $model.edit.frame.isEnabled) {
                    BackgroundSection(model: model)
                }
                InspectorSection(id: "frame", title: L("Frame"), symbol: "macwindow") { frameSection }
                if model.hasCamera {
                    InspectorSection(id: "camera", title: L("Camera"), symbol: "person.crop.circle", isOn: $model.edit.camera.isVisible) {
                        cameraSection
                    }
                }
                InspectorSection(id: "pointer", title: L("Pointer"), symbol: "cursorarrow", isOn: $model.edit.cursor.isVisible) { pointerSection }
                InspectorSection(id: "motion", title: L("Motion"), symbol: "wind") { motionSection }
                InspectorSection(id: "speed", title: L("Speed"), symbol: "gauge.with.dots.needle.67percent") { speedSection }
                if model.hasMicrophone || !model.edit.captions.isEmpty {
                    InspectorSection(id: "captions", title: L("Captions"), symbol: "captions.bubble") { CaptionsSection(model: model) }
                }
                InspectorSection(id: "overlays", title: L("Overlays"), symbol: "pencil.tip.crop.circle") { overlaysSection }
                InspectorSection(id: "titles", title: L("Titles & Chapters"), symbol: "textformat.size") { TitlesSection(model: model) }
                if model.hasSystemAudio || model.hasMicrophone {
                    InspectorSection(id: "audio", title: L("Audio"), symbol: "speaker.wave.2") { audioSection }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert(L("Save Style"), isPresented: $isNamingStyle) {
            TextField(L("Name"), text: $styleName)
            Button(L("Save")) {
                let name = styleName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { model.saveStyle(named: name) }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Saves the background, frame, camera, pointer, captions, audio and title cards so you can use them on other recordings."))
        }
    }

    // MARK: - Styles

    private var stylesBar: some View {
        HStack {
            Menu {
                if model.styles.isEmpty {
                    Text(L("No saved styles yet"))
                } else {
                    ForEach(model.styles) { style in
                        Button(style.id == model.defaultStyleID ? LF("%@ (default)", style.name) : style.name) { model.applyStyle(style) }
                    }
                }
                Divider()
                Button(L("Save Style…")) {
                    styleName = ""
                    isNamingStyle = true
                }
                if !model.styles.isEmpty {
                    Menu(L("Use for New Recordings")) {
                        Button(L("Built-in Look")) { model.setDefaultStyle(nil) }
                        ForEach(model.styles) { style in
                            Toggle(style.name, isOn: Binding(get: { model.defaultStyleID == style.id }, set: { if $0 { model.setDefaultStyle(style.id) } }))
                        }
                    }
                    Menu(L("Delete Style")) {
                        ForEach(model.styles) { style in
                            Button(style.name, role: .destructive) { model.deleteStyle(style.id) }
                        }
                    }
                }
            } label: {
                Label(L("Style"), systemImage: "paintpalette")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L("Apply a saved style or save this look"))
            Spacer()
            Button {
                model.undoManager?.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canRedo)
            .help(L("Redo (⇧⌘Z)"))
        }
        .controlSize(.small)
    }

    // MARK: - Zoom

    private var zoomSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Zooms follow your clicks and typing. Select one on the timeline to change it."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Add Zoom")) { model.addZoom() }
                Button(L("Suggest Zooms")) { model.suggestZooms() }
                    .help(L("Replace the zooms with suggestions from your clicks and typing"))
            }
            .controlSize(.small)
        }
    }

    // MARK: - Frame

    private var frameSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(L("Device"), selection: $model.edit.deviceFrame) {
                Text(L("None")).tag(DeviceFrame.none)
                Text(L("Browser")).tag(DeviceFrame.browser)
                Text(L("Laptop")).tag(DeviceFrame.laptop)
            }
            .pickerStyle(.segmented)
            if model.edit.deviceFrame == .browser {
                TextField(L("Address"), text: $model.edit.browserAddress)
                    .textFieldStyle(.roundedBorder)
                    .help(L("Text shown in the browser's address field"))
            }
            if model.isWindowRecording && model.edit.deviceFrame == .none {
                Text(L("Window recordings keep the window's own rounded corners."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                InspectorSlider(title: L("Padding"), value: $model.edit.frame.padding, range: 0...200, format: "%.0f")
                InspectorSlider(title: L("Corner radius"), value: $model.edit.frame.cornerRadius, range: 0...40, format: "%.0f")
                InspectorSlider(title: L("Shadow"), value: $model.edit.frame.shadowRadius, range: 0...80, format: "%.0f")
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
            Picker(L("Shape"), selection: $model.edit.camera.style.shape) {
                ForEach(CameraShape.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
            }
            if model.edit.camera.style.shape == .roundedRectangle {
                InspectorSlider(title: L("Rounding"), value: $model.edit.camera.style.cornerFraction, range: 0.05...0.5, format: "%.2f")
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
            Divider()
            Text(L("Change the layout over time"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(CameraArrangement.allCases, id: \.self) { arrangement in
                    Button {
                        model.addCameraSegment(arrangement)
                    } label: {
                        Label(arrangement.title, systemImage: arrangement.symbolName)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .controlSize(.small)
            .help(L("Switches the layout at the playhead, or over the selected part"))
        }
        .disabled(!model.edit.camera.isVisible)
        .opacity(model.edit.camera.isVisible ? 1 : 0.5)
    }

    // MARK: - Pointer

    private var pointerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                InspectorSlider(title: L("Size"), value: $model.edit.cursor.scale, range: 0.8...3, format: "%.1f×")
                InspectorSlider(title: L("Smoothing"), value: $model.edit.cursor.smoothing, range: 0...1, format: "%.2f")
                Toggle(L("Hide when not moving"), isOn: $model.edit.cursor.hidesWhenIdle)
                Toggle(L("Press animation on clicks"), isOn: $model.edit.cursor.clickAnimation)
            }
            .disabled(!model.edit.cursor.isVisible)
            .opacity(model.edit.cursor.isVisible ? 1 : 0.5)
            Toggle(L("Show clicks"), isOn: $model.edit.cursor.clickRipples)
            if model.edit.cursor.clickRipples {
                Picker(L("Click effect"), selection: $model.edit.cursor.rippleStyle) {
                    Text(L("Ring")).tag(RippleStyle.ring)
                    Text(L("Pulse")).tag(RippleStyle.pulse)
                    Text(L("None")).tag(RippleStyle.none)
                }
                .pickerStyle(.segmented)
                if model.edit.cursor.rippleStyle != .none {
                    ColorPicker(
                        L("Click color"),
                        selection: Binding(
                            get: { Color(nsColor: model.edit.cursor.rippleColor.nsColor) },
                            set: { model.edit.cursor.rippleColor = RGBAColor(nsColor: NSColor($0)) }),
                        supportsOpacity: false)
                }
            }
            Toggle(L("Highlight the pointer"), isOn: $model.edit.cursor.highlight)
            if model.hasKeystrokes {
                Toggle(L("Show keystrokes"), isOn: $model.edit.showsKeystrokes)
            }
        }
    }

    // MARK: - Motion

    private var motionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(L("Motion blur"), isOn: $model.edit.motionBlur)
                .help(L("Blurs fast zooms, pans and pointer moves like a camera would"))
            InspectorSlider(title: L("Amount"), value: $model.edit.motionBlurAmount, range: 0.1...1, format: "%.1f")
                .disabled(!model.edit.motionBlur)
                .opacity(model.edit.motionBlur ? 1 : 0.5)
        }
    }

    // MARK: - Speed

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Speed up quiet stretches where nothing moves, or select a part on the timeline and pick a speed."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Speed Up Pauses")) { model.speedUpPauses() }
                    .help(L("Plays pauses longer than 2 seconds without pointer, keys or voice at 4×"))
                Menu(L("Add Speed")) {
                    ForEach(SpeedSegment.allowedRates, id: \.self) { rate in
                        Button(StudioTimeline.rateLabel(rate)) { model.addSpeedSegment(rate: rate) }
                    }
                }
                .fixedSize()
            }
            .controlSize(.small)
            if !model.edit.speedSegments.isEmpty {
                Button(L("Remove All Speed Changes"), role: .destructive) { model.edit.speedSegments = [] }
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Overlays

    private var overlaysSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Draw arrows, boxes, text and steps over the video. They stay on the content when it zooms."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Add Overlay…")) { model.addOverlay() }
                .controlSize(.small)
            ForEach(model.edit.overlays) { overlay in
                HStack {
                    Button {
                        model.selectedItem = .overlay(overlay.id)
                        model.seek(toSource: overlay.start)
                    } label: {
                        HStack {
                            Text(timecode(overlay.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(StudioTimeline.overlayLabel(overlay)).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        model.editOverlay(overlay.id)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help(L("Edit"))
                }
                .font(.callout)
            }
        }
    }

    // MARK: - Audio

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.hasMicrophone {
                volume(L("Microphone"), value: $model.edit.microphoneVolume)
                Toggle(L("Enhance voice"), isOn: $model.edit.audio.enhanceVoice)
                    .help(L("Removes rumble and room noise, evens out the level and adds clarity"))
            }
            if model.hasSystemAudio {
                volume(L("System audio"), value: $model.edit.systemVolume)
                Toggle(L("Level system audio"), isOn: $model.edit.audio.normalizeSystemAudio)
            }
            Picker(L("Loudness"), selection: $model.edit.audio.targetLoudness) {
                Text(L("Social (−14 LUFS)")).tag(-14.0)
                Text(L("Standard (−16 LUFS)")).tag(-16.0)
                Text(L("Podcast (−19 LUFS)")).tag(-19.0)
            }
            .disabled(!model.edit.audio.enhanceVoice && !model.edit.audio.normalizeSystemAudio)
            if model.isProcessingAudio {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L("Enhancing audio…")).font(.caption).foregroundStyle(.secondary)
                }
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

// MARK: - Building blocks

/// A collapsible inspector section that remembers whether it is open.
struct InspectorSection<Content: View>: View {
    var id: String
    var title: String
    var symbol: String
    var isOn: Binding<Bool>?
    @ViewBuilder var content: Content
    @AppStorage private var isExpanded: Bool

    init(id: String, title: String, symbol: String, isOn: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.isOn = isOn
        self.content = content()
        _isExpanded = AppStorage(wrappedValue: ["zoom", "background", "camera", "pointer"].contains(id), "studioInspector.\(id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Image(systemName: symbol)
                            .frame(width: 18)
                            .foregroundStyle(.secondary)
                        Text(title).font(.headline)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(isExpanded ? L("Expanded") : L("Collapsed"))
                if let isOn {
                    Toggle("", isOn: isOn)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel(LF("Show %@", title))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if isExpanded {
                content
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
            Divider()
        }
    }
}

struct InspectorSlider: View {
    var title: String
    @Binding var value: CGFloat
    var range: ClosedRange<CGFloat>
    var format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: format, value)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .accessibilityLabel(title)
        }
    }
}

// MARK: - Selection

/// Settings of the block selected on the timeline.
private struct SelectionPanel: View {
    @Bindable var model: RecordingEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.selectedItem {
            case .zoom:
                if let zoom = model.selectedZoom { zoomControls(zoom) }
            case .camera:
                if let segment = model.selectedCameraSegment {
                    header(L("Camera Layout"), start: segment.start, end: segment.end)
                    Picker(L("Layout"), selection: Binding(get: { segment.arrangement }, set: { model.setArrangement($0, for: segment.id) })) {
                        ForEach(CameraArrangement.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                    }
                }
            case .speed:
                if let segment = model.selectedSpeedSegment {
                    header(L("Speed"), start: segment.start, end: segment.end)
                    Picker(L("Speed"), selection: Binding(get: { segment.rate }, set: { model.setRate($0, for: segment.id) })) {
                        ForEach(SpeedSegment.allowedRates, id: \.self) { Text(StudioTimeline.rateLabel($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(LF("Plays in %@ instead of %@", timecode((segment.end - segment.start) / segment.rate), timecode(segment.end - segment.start)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .overlay:
                if let overlay = model.selectedOverlay {
                    header(L("Overlay"), start: overlay.start, end: overlay.end)
                    Button(L("Edit Overlay…")) { model.editOverlay(overlay.id) }
                }
            case .caption:
                if let caption = model.selectedCaption {
                    header(L("Caption"), start: caption.start, end: caption.end)
                    TextField(
                        L("Caption text"), text: Binding(get: { caption.text }, set: { model.updateCaptionText(caption.id, $0) }), axis: .vertical
                    )
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                }
            case .chapter(let id):
                if let chapter = model.edit.chapters.first(where: { $0.id == id }) {
                    Text(LF("Chapter at %@", timecode(chapter.time))).font(.headline)
                    TextField(L("Chapter title"), text: Binding(get: { chapter.title }, set: { model.renameChapter(id, to: $0) }))
                        .textFieldStyle(.roundedBorder)
                }
            case .intro:
                Text(L("Intro")).font(.headline)
                TitleCardEditor(model: model, isIntro: true)
            case .outro:
                Text(L("Outro")).font(.headline)
                TitleCardEditor(model: model, isIntro: false)
            case nil:
                EmptyView()
            }
            Button(model.selectedItem == .intro || model.selectedItem == .outro ? L("Remove Card") : L("Delete"), role: .destructive) {
                model.deleteSelectedItem()
            }
            .controlSize(.small)
        }
    }

    private func header(_ title: String, start: Double, end: Double) -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Text(verbatim: "\(timecode(start)) – \(timecode(end))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func zoomControls(_ zoom: ZoomSegment) -> some View {
        header(L("Zoom"), start: zoom.start, end: zoom.end)
        InspectorSlider(
            title: L("Magnification"),
            value: Binding(get: { zoom.scale }, set: { value in model.updateZoom(zoom.id) { $0.scale = value } }), range: 1.1...4, format: "%.1f×")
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
    }
}

// MARK: - Background

private struct BackgroundSection: View {
    @Bindable var model: RecordingEditorModel

    private enum Source: Hashable { case style, desktop, image }

    private var source: Source {
        switch model.edit.backgroundImage {
        case nil: .style
        case "desktop.jpg": .desktop
        default: .image
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // A closure rather than `set: select`: Swift 6.2's IR generation crashes on that method reference.
            Picker(L("Source"), selection: Binding(get: { source }, set: { select($0) })) {
                Text(L("Color")).tag(Source.style)
                if model.hasDesktopBackground { Text(L("Desktop")).tag(Source.desktop) }
                Text(L("Image")).tag(Source.image)
            }
            .pickerStyle(.segmented)
            switch source {
            case .style:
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
            case .desktop, .image:
                if source == .image {
                    Button(L("Choose Image…")) { chooseImage() }
                        .controlSize(.small)
                }
                InspectorSlider(title: L("Blur"), value: $model.edit.backgroundBlur, range: 0...60, format: "%.0f")
            }
        }
        .disabled(!model.edit.frame.isEnabled)
        .opacity(model.edit.frame.isEnabled ? 1 : 0.5)
    }

    private func select(_ value: Source) {
        switch value {
        case .style: model.edit.backgroundImage = nil
        case .desktop:
            model.edit.backgroundImage = "desktop.jpg"
            if model.edit.backgroundBlur == 0 { model.edit.backgroundBlur = 24 }
        case .image: chooseImage()
        }
    }

    private func chooseImage() {
        model.chooseImage(prefix: "background") { name in
            model.edit.backgroundImage = name
        }
    }
}

// MARK: - Captions

private struct CaptionsSection: View {
    @Bindable var model: RecordingEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.hasMicrophone {
                let locales = model.availableCaptionLocales
                if locales.isEmpty {
                    Text(L("This Mac has no on-device speech recognition languages. Add one in System Settings → Keyboard → Dictation."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker(L("Language"), selection: $model.captionLocaleID) {
                        ForEach(locales, id: \.identifier) { locale in
                            Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                        }
                    }
                    if let progress = model.captionProgress {
                        HStack {
                            ProgressView(value: progress)
                            Button(L("Cancel")) { model.cancelCaptions() }
                                .controlSize(.small)
                        }
                        Text(L("Transcribing on this Mac…")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button(model.edit.captions.isEmpty ? L("Generate Captions") : L("Generate Again")) { model.generateCaptions() }
                            .controlSize(.small)
                            .help(L("Transcribes your voice on this Mac; nothing is uploaded"))
                    }
                }
                if let error = model.captionError {
                    Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !model.edit.captions.isEmpty {
                Toggle(L("Show captions"), isOn: $model.edit.captionStyle.isVisible)
                Picker(L("Look"), selection: $model.edit.captionStyle.look) {
                    Text(L("Bar")).tag(CaptionStyle.Look.bar)
                    Text(L("Pill")).tag(CaptionStyle.Look.pill)
                    Text(L("Word by word")).tag(CaptionStyle.Look.karaoke)
                }
                .pickerStyle(.segmented)
                HStack {
                    Picker(L("Position"), selection: $model.edit.captionStyle.position) {
                        Text(L("Bottom")).tag(CaptionStyle.Position.bottom)
                        Text(L("Top")).tag(CaptionStyle.Position.top)
                    }
                    Picker(L("Size"), selection: $model.edit.captionStyle.size) {
                        Text(L("Small")).tag(CaptionStyle.Size.small)
                        Text(L("Medium")).tag(CaptionStyle.Size.medium)
                        Text(L("Large")).tag(CaptionStyle.Size.large)
                    }
                }
                .labelsHidden()
                captionList
                HStack {
                    Button(L("Add Caption")) { model.addCaption() }
                    Spacer()
                    Menu(L("Export")) {
                        Button(L("SubRip (.srt)…")) { saveSubtitles(webVTT: false) }
                        Button(L("WebVTT (.vtt)…")) { saveSubtitles(webVTT: true) }
                    }
                    .fixedSize()
                }
                .controlSize(.small)
            }
        }
    }

    private var captionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.edit.captions) { caption in
                let isSelected = model.selectedItem == .caption(caption.id)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Button {
                        model.selectedItem = .caption(caption.id)
                        model.seek(toSource: caption.start)
                    } label: {
                        Text(timecode(caption.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("Go to this caption"))
                    TextField(
                        "", text: Binding(get: { caption.text }, set: { model.updateCaptionText(caption.id, $0) }), axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .lineLimit(1...3)
                    .accessibilityLabel(LF("Caption at %@", timecode(caption.start)))
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 4).fill(isSelected ? Color.accentColor.opacity(0.12) : .clear))
            }
        }
        .frame(maxHeight: 260)
    }

    private func saveSubtitles(webVTT: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: webVTT ? "vtt" : "srt") ?? .plainText]
        panel.nameFieldStringValue = model.title + (webVTT ? ".vtt" : ".srt")
        let text = model.subtitles(webVTT: webVTT)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

// MARK: - Titles and chapters

private struct TitlesSection: View {
    @Bindable var model: RecordingEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $model.edit.intro.isEnabled) { Text(L("Intro")).font(.subheadline.weight(.semibold)) }
            if model.edit.intro.isEnabled { TitleCardEditor(model: model, isIntro: true) }
            Divider()
            Toggle(isOn: $model.edit.outro.isEnabled) { Text(L("Outro")).font(.subheadline.weight(.semibold)) }
            if model.edit.outro.isEnabled { TitleCardEditor(model: model, isIntro: false) }
            Divider()
            HStack {
                Text(L("Chapters")).font(.subheadline.weight(.semibold))
                Spacer()
                Button(L("Add at Playhead")) { model.addChapter() }
                    .controlSize(.small)
            }
            ForEach(model.edit.chapters) { chapter in
                HStack(spacing: 6) {
                    Button {
                        model.selectedItem = .chapter(chapter.id)
                        model.seek(toSource: chapter.time)
                    } label: {
                        Text(timecode(chapter.time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    TextField("", text: Binding(get: { chapter.title }, set: { model.renameChapter(chapter.id, to: $0) }))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .accessibilityLabel(LF("Chapter at %@", timecode(chapter.time)))
                    Button {
                        model.edit.chapters.removeAll { $0.id == chapter.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(L("Delete"))
                }
            }
            if !model.edit.chapters.isEmpty {
                Button(L("Copy Chapter List")) { model.copyChapterList() }
                    .controlSize(.small)
                    .help(L("Copies “0:00 Title” lines for a video description"))
            } else {
                Text(L("Chapters let viewers jump to parts of the video. MP4 exports include them."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

}

/// Title, subtitle, length and logo of the intro or outro card.
private struct TitleCardEditor: View {
    @Bindable var model: RecordingEditorModel
    var isIntro: Bool

    private var card: Binding<TitleCard> { isIntro ? $model.edit.intro : $model.edit.outro }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("Title"), text: card.title)
                .textFieldStyle(.roundedBorder)
            TextField(L("Subtitle"), text: card.subtitle)
                .textFieldStyle(.roundedBorder)
            InspectorSlider(
                title: L("Duration"),
                value: Binding(get: { CGFloat(card.wrappedValue.duration) }, set: { card.wrappedValue.duration = Double($0) }), range: 1...5,
                format: "%.1f s")
            HStack {
                Button(card.wrappedValue.logo == nil ? L("Add Logo…") : L("Change Logo…")) {
                    model.chooseImage(prefix: isIntro ? "intro-logo" : "outro-logo") { name in card.wrappedValue.logo = name }
                }
                if card.wrappedValue.logo != nil {
                    Button(L("Remove Logo")) { card.wrappedValue.logo = nil }
                }
                Spacer()
                Button(L("Preview")) { if isIntro { model.previewIntro() } else { model.previewOutro() } }
            }
            .controlSize(.small)
        }
    }
}

extension RecordingEditorModel {
    /// The pointer position at `time`, used to pin a zoom's focus.
    func cursorPositionForFocus(at time: Double) -> CGPoint {
        CursorTrack(events: project.events, duration: duration, smoothing: edit.cursor.smoothing).focusPosition(at: time)
    }
}
