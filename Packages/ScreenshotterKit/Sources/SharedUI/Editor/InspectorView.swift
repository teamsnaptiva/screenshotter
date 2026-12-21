import AnnotationKit
import AppKit
import SettingsKit
import SwiftUI

/// Right-hand inspector of the editor: style, beautifier and layers.
struct InspectorView: View {
    let controller: EditorWindowController
    @Bindable var viewModel: EditorViewModel

    /// Panel width minus padding; content is laid out to exactly this width so it never widens the panel.
    static let width: CGFloat = 272
    static let contentWidth: CGFloat = width - 28

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $viewModel.inspectorTab) {
                Text(L("Style")).tag(EditorViewModel.InspectorTab.style)
                Text(L("Beautify")).tag(EditorViewModel.InspectorTab.beautify)
                Text(L("Layers")).tag(EditorViewModel.InspectorTab.layers)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)
            Divider()
            switch viewModel.inspectorTab {
            case .style:
                ScrollView { StyleInspector(model: viewModel.model).frame(width: Self.contentWidth).padding(14) }
            case .beautify:
                ScrollView { BeautifyInspector(model: viewModel.model).frame(width: Self.contentWidth).padding(14) }
            case .layers:
                LayersInspector(model: viewModel.model)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

// MARK: - Style

private struct StyleInspector: View {
    var model: AnnotationEditorModel

    var body: some View {
        let style = model.displayedStyle
        let capabilities = model.displayedCapabilities
        VStack(alignment: .leading, spacing: 16) {
            header

            if capabilities.isEmpty {
                Text(L("Choose a tool or select an annotation to change its style."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if capabilities.contains(.color) {
                section(L("Color")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 6), count: 8), alignment: .leading, spacing: 6) {
                        ForEach(Array(model.settings.palette.enumerated()), id: \.offset) { _, color in
                            ColorSwatch(color: Color(nsColor: color.nsColor), isSelected: color.hexString == style.color.hexString, size: 18) {
                                model.updateStyle { $0.color = color }
                            }
                        }
                    }
                    ColorPicker(
                        L("Custom"),
                        selection: Binding(
                            get: { Color(nsColor: style.color.nsColor) },
                            set: { newValue in model.updateStyle { $0.color = RGBAColor(nsColor: NSColor(newValue)) } }
                        ), supportsOpacity: true)
                }
            }

            if capabilities.contains(.lineWidth) {
                slider(L("Stroke width"), value: style.lineWidth, range: 1...30, format: "%.0f pt") { value in
                    model.updateStyle { $0.lineWidth = value }
                }
            }
            if capabilities.contains(.fontSize) {
                slider(L("Size"), value: style.fontSize, range: 8...160, format: "%.0f pt") { value in
                    model.updateStyle { $0.fontSize = value }
                }
            }
            if capabilities.contains(.intensity) {
                slider(L("Strength"), value: style.intensity, range: 2...60, format: "%.0f") { value in
                    model.updateStyle { $0.intensity = value }
                }
            }
            if capabilities.contains(.cornerRadius) {
                slider(L("Corner radius"), value: style.cornerRadius, range: 0...60, format: "%.0f pt") { value in
                    model.updateStyle { $0.cornerRadius = value }
                }
            }
            if capabilities.contains(.opacity) {
                slider(L("Opacity"), value: style.opacity, range: 0.1...1, format: "%.0f%%", displayMultiplier: 100) { value in
                    model.updateStyle { $0.opacity = value }
                }
            }
            if capabilities.contains(.fill) {
                section(L("Fill")) {
                    Picker("", selection: Binding(get: { style.fill }, set: { value in model.updateStyle { $0.fill = value } })) {
                        ForEach(ShapeFillStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            if capabilities.contains(.arrowHead) {
                section(L("Arrow head")) {
                    Picker("", selection: Binding(get: { style.arrowHead }, set: { value in model.updateStyle { $0.arrowHead = value } })) {
                        ForEach(ArrowHeadStyle.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                    }
                    .labelsHidden()
                    Text(L("Drag the middle handle of a selected arrow to curve it."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if capabilities.contains(.textBackground) {
                section(L("Text style")) {
                    Picker("", selection: Binding(get: { style.textBackground }, set: { value in model.updateStyle { $0.textBackground = value } })) {
                        ForEach(TextBackgroundStyle.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if capabilities.contains(.counterStyle) {
                section(L("Badge shape")) {
                    Picker("", selection: Binding(get: { style.counterShape }, set: { value in model.updateStyle { $0.counterShape = value } })) {
                        ForEach(CounterShape.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                section(L("Badge style")) {
                    Picker("", selection: Binding(get: { style.counterFill }, set: { value in model.updateStyle { $0.counterFill = value } })) {
                        ForEach(CounterFill.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName(for: style.counterShape)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                section(L("Numbering")) {
                    CounterNumberingPicker(model: model)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if capabilities.contains(.stampSymbol) {
                section(L("Emoji")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 6), spacing: 4) {
                        ForEach(StyleBarView.stamps, id: \.self) { stamp in
                            Button {
                                model.setStampSymbol(stamp)
                            } label: {
                                Text(stamp).font(.system(size: 20))
                                    .frame(width: 30, height: 30)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6).fill(model.settings.lastStamp == stamp ? Color.accentColor.opacity(0.25) : .clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if capabilities.contains(.shadow) {
                Toggle(L("Drop shadow"), isOn: Binding(get: { style.shadow }, set: { value in model.updateStyle { $0.shadow = value } }))
            }

            if !model.selection.isEmpty {
                Divider()
                section(L("Arrange")) {
                    HStack {
                        Button {
                            model.bringSelectionToFront()
                        } label: {
                            Label(L("Front"), systemImage: "square.3.layers.3d.top.filled")
                        }
                        Button {
                            model.sendSelectionToBack()
                        } label: {
                            Label(L("Back"), systemImage: "square.3.layers.3d.bottom.filled")
                        }
                    }
                    HStack {
                        Button {
                            model.duplicateSelection()
                        } label: {
                            Label(L("Duplicate"), systemImage: "plus.square.on.square")
                        }
                        Button(role: .destructive) {
                            model.deleteSelection()
                        } label: {
                            Label(L("Delete"), systemImage: "trash")
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let single = model.singleSelection {
                Image(systemName: single.kind.symbolName)
                Text(single.kind.title).font(.headline)
            } else if model.selection.count > 1 {
                Image(systemName: "square.on.square")
                Text(LF("%lld selected", model.selection.count)).font(.headline)
            } else {
                Image(systemName: model.tool.symbolName)
                Text(model.tool.title).font(.headline)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func slider(
        _ title: String, value: CGFloat, range: ClosedRange<CGFloat>, format: String, displayMultiplier: CGFloat = 1, onChange: @escaping (CGFloat) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: format, value * displayMultiplier))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value }, set: { onChange($0.rounded(toPlaces: range.upperBound <= 1 ? 2 : 0)) }), in: range)
                .accessibilityLabel(title)
        }
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let factor = pow(10, CGFloat(places))
        return (self * factor).rounded() / factor
    }
}

// MARK: - Beautify

private struct BeautifyInspector: View {
    var model: AnnotationEditorModel

    private var beautify: BeautifyStyle { model.document.beautify }

    private func update(_ change: (inout BeautifyStyle) -> Void) {
        var copy = beautify
        change(&copy)
        model.setBeautify(copy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: Binding(get: { beautify.isEnabled }, set: { value in update { $0.isEnabled = value } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Background")).font(.headline)
                    Text(L("Frame the screenshot on a background for sharing."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Group {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: 8), count: 4), spacing: 8) {
                    ForEach(BeautifyPreset.all) { preset in
                        Button {
                            update {
                                $0.background = preset.background; $0.isEnabled = true
                            }
                        } label: {
                            BackgroundSwatch(background: preset.background)
                                .frame(width: 52, height: 36)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(Color.accentColor, lineWidth: beautify.background == preset.background ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.id)
                    }
                }
                ColorPicker(
                    L("Custom color"),
                    selection: Binding(
                        get: {
                            if case .solid(let color) = beautify.background { return Color(nsColor: color.nsColor) }
                            return .white
                        },
                        set: { value in
                            update {
                                $0.background = .solid(RGBAColor(nsColor: NSColor(value))); $0.isEnabled = true
                            }
                        }
                    ), supportsOpacity: false)

                labeledSlider(L("Padding"), value: beautify.padding, range: 0...240) { value in update { $0.padding = value } }
                labeledSlider(L("Corner radius"), value: beautify.cornerRadius, range: 0...48) { value in update { $0.cornerRadius = value } }
                labeledSlider(L("Shadow"), value: beautify.shadowRadius, range: 0...80) { value in update { $0.shadowRadius = value } }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Aspect ratio")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { beautify.aspect }, set: { value in update { $0.aspect = value } })) {
                        ForEach(BeautifyAspect.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            .disabled(!beautify.isEnabled)
            .opacity(beautify.isEnabled ? 1 : 0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func labeledSlider(_ title: String, value: CGFloat, range: ClosedRange<CGFloat>, onChange: @escaping (CGFloat) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(value)) pt").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value }, set: { onChange($0.rounded()) }), in: range)
                .accessibilityLabel(title)
        }
    }
}

struct BackgroundSwatch: View {
    var background: BeautifyBackground

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            .overlay {
                if case .transparent = background {
                    Image(systemName: "checkerboard.rectangle").foregroundStyle(.secondary)
                }
            }
    }

    private var fill: AnyShapeStyle {
        switch background {
        case .solid(let color):
            return AnyShapeStyle(Color(nsColor: color.nsColor))
        case .gradient(let start, let end, let angle):
            let radians = angle * .pi / 180
            let dx = cos(radians) / 2, dy = sin(radians) / 2
            return AnyShapeStyle(
                LinearGradient(
                    colors: [Color(nsColor: start.nsColor), Color(nsColor: end.nsColor)],
                    startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
                    endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
                ))
        case .transparent:
            return AnyShapeStyle(Color.clear)
        case .wallpaper(let id):
            if let image = Wallpaper.named(id)?.image(size: CGSize(width: 160, height: 100)) {
                return AnyShapeStyle(ImagePaint(image: Image(decorative: image, scale: 2), scale: 0.5))
            }
            return AnyShapeStyle(Color.gray)
        }
    }
}

// MARK: - Layers

private struct LayersInspector: View {
    var model: AnnotationEditorModel

    var body: some View {
        let layers = Array(model.document.annotations.reversed())
        if layers.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "square.3.layers.3d").font(.system(size: 28)).foregroundStyle(.tertiary)
                Text(L("No annotations yet")).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(
                selection: Binding(
                    get: { model.selection },
                    set: {
                        model.tool = .select; model.selection = $0
                    })
            ) {
                ForEach(layers) { annotation in
                    HStack(spacing: 8) {
                        Image(systemName: annotation.kind.symbolName)
                            .foregroundStyle(Color(nsColor: annotation.style.color.nsColor))
                            .frame(width: 18)
                        Text(layerTitle(annotation))
                            .lineLimit(1)
                            .foregroundStyle(annotation.isHidden ? .secondary : .primary)
                        Spacer()
                        Button {
                            model.setLocked(!annotation.isLocked, for: annotation.id)
                        } label: {
                            Image(systemName: annotation.isLocked ? "lock.fill" : "lock.open")
                                .foregroundStyle(annotation.isLocked ? .primary : .tertiary)
                        }
                        .buttonStyle(.plain)
                        .help(annotation.isLocked ? L("Unlock") : L("Lock"))
                        Button {
                            model.setHidden(!annotation.isHidden, for: annotation.id)
                        } label: {
                            Image(systemName: annotation.isHidden ? "eye.slash" : "eye")
                                .foregroundStyle(annotation.isHidden ? .tertiary : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(annotation.isHidden ? L("Show") : L("Hide"))
                    }
                    .tag(annotation.id)
                }
                .onMove { source, destination in model.moveLayers(fromOffsets: source, toOffset: destination) }
            }
            .listStyle(.inset)
        }
    }

    private func layerTitle(_ annotation: Annotation) -> String {
        switch annotation.shape {
        case .text(_, let string): string.isEmpty ? annotation.kind.title : string.replacingOccurrences(of: "\n", with: " ")
        case .counter(_, let number): "\(annotation.kind.title) \(annotation.style.counterNumbering.label(for: number))"
        case .stamp(_, let symbol): "\(annotation.kind.title) \(symbol)"
        default: annotation.kind.title
        }
    }
}
