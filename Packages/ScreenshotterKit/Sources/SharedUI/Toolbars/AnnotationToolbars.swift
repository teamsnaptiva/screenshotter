import AnnotationKit
import AppKit
import SettingsKit
import SwiftUI

/// Vertical or horizontal strip of annotation tools.
struct ToolPaletteView: View {
    var model: AnnotationEditorModel
    var axis: Axis = .vertical

    var body: some View {
        let settings = model.settings
        let size = settings.toolbarSize
        let tools = settings.values.visibleTools.filter { model.allowedTools?.contains($0) ?? true }
        let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        layout {
            ForEach(tools) { tool in
                ToolbarIconButton(
                    symbol: tool.symbolName,
                    help: tool.helpText,
                    isSelected: model.tool == tool,
                    size: size.buttonSize,
                    iconSize: size.iconSize
                ) {
                    model.tool = tool
                }
            }
        }
        .padding(5)
        .background(HUDBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Annotation tools"))
    }
}

struct CounterNumberingPicker: View {
    var model: AnnotationEditorModel

    var body: some View {
        let numbering = Binding(
            get: { model.displayedStyle.counterNumbering },
            set: { value in model.updateStyle { $0.counterNumbering = value } })
        Picker(L("Numbering"), selection: numbering) {
            ForEach(CounterNumbering.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }
}

/// Contextual style controls for the active tool or selection.
struct StyleBarView: View {
    var model: AnnotationEditorModel
    var showsPalette = true

    private static let lineWidths: [CGFloat] = [2, 4, 6, 10]
    private static let fontSizes: [CGFloat] = [16, 24, 36, 52]
    private static let intensities: [CGFloat] = [6, 12, 20, 32]
    static let stamps = [
        "👍", "👎", "✅", "❌", "⭐️", "❤️",
        "🔥", "⚠️", "❓", "❗️", "💡", "👀",
        "🎉", "🚀", "😀", "😂", "😍", "🤔",
        "👉", "👈", "👆", "👇", "🐛", "📌",
        "⬅️", "➡️", "⬆️", "⬇️", "🔍", "🎯",
    ]

    var body: some View {
        let style = model.displayedStyle
        let capabilities = model.displayedCapabilities
        HStack(spacing: 8) {
            if capabilities.contains(.color) && showsPalette {
                paletteView(selected: style.color)
                divider
            }
            if capabilities.contains(.lineWidth) {
                sizePicker(values: Self.lineWidths, current: style.lineWidth, label: L("Stroke width")) { value in
                    model.updateStyle { $0.lineWidth = value }
                }
            }
            if capabilities.contains(.fontSize) {
                sizePicker(values: Self.fontSizes, current: style.fontSize, label: L("Size")) { value in
                    model.updateStyle { $0.fontSize = value }
                }
            }
            if capabilities.contains(.intensity) {
                sizePicker(values: Self.intensities, current: style.intensity, label: L("Strength")) { value in
                    model.updateStyle { $0.intensity = value }
                }
            }
            if capabilities.contains(.fill) {
                menuButton(symbol: style.fill.symbolName, help: L("Fill")) {
                    ForEach(ShapeFillStyle.allCases, id: \.self) { fill in
                        Button {
                            model.updateStyle { $0.fill = fill }
                        } label: {
                            Label(fill.title, systemImage: fill.symbolName)
                        }
                    }
                }
            }
            if capabilities.contains(.arrowHead) {
                menuButton(symbol: style.arrowHead.symbolName, help: L("Arrow head")) {
                    ForEach(ArrowHeadStyle.allCases, id: \.self) { head in
                        Button {
                            model.updateStyle { $0.arrowHead = head }
                        } label: {
                            Label(head.title, systemImage: head.symbolName)
                        }
                    }
                }
            }
            if capabilities.contains(.textBackground) {
                menuButton(symbol: style.textBackground.symbolName, help: L("Text style")) {
                    ForEach(TextBackgroundStyle.allCases, id: \.self) { background in
                        Button {
                            model.updateStyle { $0.textBackground = background }
                        } label: {
                            Label(background.title, systemImage: background.symbolName)
                        }
                    }
                }
            }
            if capabilities.contains(.counterStyle) {
                menuButton(symbol: style.counterShape.symbolName, help: L("Badge shape")) {
                    ForEach(CounterShape.allCases, id: \.self) { shape in
                        Button {
                            model.updateStyle { $0.counterShape = shape }
                        } label: {
                            Label(shape.title, systemImage: shape.symbolName)
                        }
                    }
                }
                menuButton(symbol: style.counterFill.symbolName(for: style.counterShape), help: L("Badge style")) {
                    ForEach(CounterFill.allCases, id: \.self) { fill in
                        Button {
                            model.updateStyle { $0.counterFill = fill }
                        } label: {
                            Label(fill.title, systemImage: fill.symbolName(for: style.counterShape))
                        }
                    }
                }
                menuButton(symbol: "list.number", help: L("Numbering")) {
                    CounterNumberingPicker(model: model).pickerStyle(.inline)
                }
            }
            if capabilities.contains(.cornerRadius) {
                ToolbarIconButton(
                    symbol: style.cornerRadius > 0 ? "app" : "square",
                    help: style.cornerRadius > 0 ? L("Rounded corners") : L("Square corners"),
                    size: 26,
                    iconSize: 13
                ) {
                    model.updateStyle { $0.cornerRadius = $0.cornerRadius > 0 ? 0 : 8 }
                }
            }
            if let single = model.singleSelection, case .spotlight(_, let elliptical) = single.shape {
                ToolbarIconButton(symbol: elliptical ? "circle" : "rectangle", help: L("Spotlight shape"), size: 26, iconSize: 13) {
                    model.setSpotlightElliptical(!elliptical)
                }
            }
            if capabilities.contains(.stampSymbol) {
                Menu {
                    ForEach(Self.stamps, id: \.self) { stamp in
                        Button(stamp) { model.setStampSymbol(stamp) }
                    }
                } label: {
                    Text(model.settings.lastStamp).font(.system(size: 16))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("Choose emoji"))
            }
            if capabilities.contains(.shadow) {
                ToolbarIconButton(
                    symbol: style.shadow ? "square.filled.on.square" : "square.on.square.dashed",
                    help: style.shadow ? L("Shadow on") : L("Shadow off"),
                    isSelected: style.shadow,
                    size: 26,
                    iconSize: 13
                ) {
                    model.updateStyle { $0.shadow.toggle() }
                }
            }
            if capabilities.contains(.opacity) {
                Menu {
                    ForEach([1.0, 0.75, 0.5, 0.25], id: \.self) { value in
                        Button("\(Int(value * 100))%") { model.updateStyle { $0.opacity = value } }
                    }
                } label: {
                    Text(verbatim: "\(Int((style.opacity * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L("Opacity"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minHeight: 36)
        .background(HUDBackground())
    }

    private var divider: some View {
        Divider().frame(height: 18)
    }

    @ViewBuilder
    private func paletteView(selected: RGBAColor) -> some View {
        HStack(spacing: 1) {
            ForEach(Array(model.settings.palette.enumerated()), id: \.offset) { _, color in
                ColorSwatch(color: Color(nsColor: color.nsColor), isSelected: color.hexString == selected.hexString && color.alpha == selected.alpha) {
                    model.updateStyle { $0.color = color }
                }
                .help(color.hexString)
                .accessibilityLabel(LF("Color %@", color.hexString))
            }
            Button {
                ColorPanelCoordinator.shared.present(initial: selected) { color in
                    model.updateStyle { $0.color = color }
                }
            } label: {
                Image(systemName: "eyedropper.halffull")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Custom color…"))
            .accessibilityLabel(L("Custom color…"))
        }
    }

    private func sizePicker(values: [CGFloat], current: CGFloat, label: String, onSelect: @escaping (CGFloat) -> Void) -> some View {
        let nearest = values.min { abs($0 - current) < abs($1 - current) } ?? values[0]
        return HStack(spacing: 1) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                Button {
                    onSelect(value)
                } label: {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 4 + CGFloat(index) * 3, height: 4 + CGFloat(index) * 3)
                        .frame(width: 22, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(value == nearest ? Color.accentColor.opacity(0.25) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(label): \(Int(value))")
                .accessibilityLabel("\(label) \(Int(value))")
            }
        }
    }

    private func menuButton<Content: View>(symbol: String, help: String, @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A button in an action bar.
struct ToolbarAction: Identifiable {
    var id: String
    var symbol: String
    var title: String
    var isEnabled = true
    var tint: Color? = nil
    var action: () -> Void
}

/// A horizontal bar of actions (undo, copy, save, …).
struct ActionBarView: View {
    var groups: [[ToolbarAction]]
    var size: ToolbarSize = .regular

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Divider().frame(height: 18).padding(.horizontal, 3)
                }
                ForEach(group) { item in
                    ToolbarIconButton(
                        symbol: item.symbol,
                        help: item.title,
                        isEnabled: item.isEnabled,
                        size: size.buttonSize,
                        iconSize: size.iconSize,
                        tint: item.tint,
                        action: item.action
                    )
                }
            }
        }
        .padding(5)
        .background(HUDBackground())
    }
}

/// Presents the shared color panel above the overlay and reports picked colors.
@MainActor
final class ColorPanelCoordinator: NSObject {
    static let shared = ColorPanelCoordinator()
    private var handler: ((RGBAColor) -> Void)?

    func present(initial: RGBAColor, handler: @escaping (RGBAColor) -> Void) {
        self.handler = handler
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        panel.color = initial.nsColor
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.level = WindowLevels.aboveOverlay
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
    }

    func dismiss() {
        let panel = NSColorPanel.shared
        if panel.isVisible { panel.orderOut(nil) }
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.level = .floating
        handler = nil
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        handler?(RGBAColor(nsColor: sender.color))
    }
}
