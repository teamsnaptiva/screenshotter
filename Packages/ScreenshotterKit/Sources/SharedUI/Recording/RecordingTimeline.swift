import AnnotationKit
import AppKit
import RecordingKit
import SwiftUI

extension CameraArrangement {
    var title: String {
        switch self {
        case .bubble: L("Bubble")
        case .fullscreen: L("Camera Only")
        case .sideBySide: L("Side by Side")
        case .hidden: L("Screen Only")
        }
    }

    var symbolName: String {
        switch self {
        case .bubble: "person.crop.circle"
        case .fullscreen: "person.fill"
        case .sideBySide: "rectangle.split.2x1"
        case .hidden: "rectangle"
        }
    }
}

/// Formats seconds as "m:ss.s".
func timecode(_ seconds: Double) -> String {
    let total = max(0, seconds)
    let minutes = Int(total) / 60
    return String(format: "%d:%04.1f", minutes, total - Double(minutes * 60))
}

/// The multi-track timeline: clip (trim, cuts, selection), zooms, camera layouts, speed, overlays, captions and
/// chapters, on a scale that can be magnified for long recordings. Blocks snap to the playhead and to each other.
struct StudioTimeline: View {
    @Bindable var model: RecordingEditorModel
    @State private var dragStart: Double?
    @State private var page = 0
    @State private var scaleAtGestureStart: Double?

    static let labelWidth: CGFloat = 28
    static let clipHeight: CGFloat = 56
    static let trackHeight: CGFloat = 24
    static let chapterHeight: CGFloat = 20
    static let rulerHeight: CGFloat = 16
    static let spacing: CGFloat = 4
    /// Width of an intro or outro tile, plus the gap that separates it from the recording.
    static let cardWidth: CGFloat = 64
    static let cardGap: CGFloat = 6

    private struct Track: Identifiable {
        enum Kind { case zoom, camera, speed, overlays, captions, chapters }
        var kind: Kind
        var symbol: String
        var help: String
        var height: CGFloat
        var id: Kind { kind }
    }

    private var tracks: [Track] {
        var tracks = [Track(kind: .zoom, symbol: "plus.magnifyingglass", help: L("Zoom"), height: Self.trackHeight)]
        if model.hasCamera { tracks.append(Track(kind: .camera, symbol: "person.crop.square", help: L("Camera layout"), height: Self.trackHeight)) }
        tracks.append(Track(kind: .speed, symbol: "gauge.with.dots.needle.67percent", help: L("Speed"), height: Self.trackHeight))
        tracks.append(Track(kind: .overlays, symbol: "pencil.tip.crop.circle", help: L("Overlays"), height: Self.trackHeight))
        if model.hasMicrophone || !model.edit.captions.isEmpty {
            tracks.append(Track(kind: .captions, symbol: "captions.bubble", help: L("Captions"), height: Self.trackHeight))
        }
        tracks.append(Track(kind: .chapters, symbol: "bookmark", help: L("Chapters"), height: Self.chapterHeight))
        return tracks
    }

    /// Height the timeline needs for its tracks.
    static func height(for model: RecordingEditorModel) -> CGFloat {
        var count = 3
        if model.hasCamera { count += 1 }
        if model.hasMicrophone || !model.edit.captions.isEmpty { count += 1 }
        let rows = CGFloat(count) * (trackHeight + spacing) + chapterHeight + spacing
        return rulerHeight + spacing + clipHeight + spacing + rows
    }

    var body: some View {
        GeometryReader { geometry in
            let viewport = max(100, geometry.size.width - Self.labelWidth)
            // Title cards are not part of the recording: they get fixed tiles before and after it.
            let lead = model.edit.intro.isEnabled ? Self.cardWidth + Self.cardGap : 0
            let trail = model.edit.outro.isEnabled ? Self.cardWidth + Self.cardGap : 0
            let width = max(50, viewport - lead - trail) * model.timelineScale
            let duration = max(0.01, model.duration)
            let pps = width / duration
            HStack(alignment: .top, spacing: 0) {
                labels
                    .frame(width: Self.labelWidth)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: model.timelineScale > 1.01) {
                        ZStack(alignment: .topLeading) {
                            // Scroll anchors, one per screenful, so playback can keep the playhead in view.
                            HStack(spacing: 0) {
                                ForEach(0..<max(1, Int(ceil(model.timelineScale))), id: \.self) { index in
                                    Color.clear.frame(width: viewport, height: 1).id(index)
                                }
                            }
                            content(width: width, pps: pps, duration: duration)
                                .padding(.leading, lead)
                            cardTiles(lead: lead, width: width)
                            Rectangle()
                                .fill(Color.red)
                                .frame(width: 2, height: geometry.size.height)
                                .offset(x: playheadX(lead: lead, width: width, pps: pps) - 1)
                                .allowsHitTesting(false)
                        }
                        .frame(width: lead + width + trail, alignment: .leading)
                    }
                    .onChange(of: model.playhead) { _, playhead in
                        guard model.timelineScale > 1.01 else { return }
                        let current = Int((lead + CGFloat(playhead) * pps) / viewport)
                        if current != page {
                            page = current
                            if model.isPlaying { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(current, anchor: .leading) } }
                        }
                    }
                    .onChange(of: model.timelineScale) { _, _ in
                        page = Int((lead + CGFloat(model.playhead) * pps) / viewport)
                        proxy.scrollTo(page, anchor: .leading)
                    }
                }
            }
        }
        .gesture(
            MagnifyGesture()
                .onChanged { value in
                    let base = scaleAtGestureStart ?? model.timelineScale
                    scaleAtGestureStart = base
                    model.timelineScale = min(40, max(1, base * value.magnification))
                }
                .onEnded { _ in scaleAtGestureStart = nil }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Timeline"))
    }

    /// The playhead's position, inside a card tile while a title card plays.
    private func playheadX(lead: CGFloat, width: CGFloat, pps: CGFloat) -> CGFloat {
        switch model.moviePosition {
        case .intro(let progress) where lead > 0: CGFloat(progress) * Self.cardWidth
        case .outro(let progress) where model.edit.outro.isEnabled: lead + width + Self.cardGap + CGFloat(progress) * Self.cardWidth
        default: lead + CGFloat(model.playhead) * pps
        }
    }

    @ViewBuilder
    private func cardTiles(lead: CGFloat, width: CGFloat) -> some View {
        let top = Self.rulerHeight + Self.spacing
        if model.edit.intro.isEnabled {
            CardTile(model: model, isIntro: true)
                .offset(x: 0, y: top)
        }
        if model.edit.outro.isEnabled {
            CardTile(model: model, isIntro: false)
                .offset(x: lead + width + Self.cardGap, y: top)
        }
    }

    private var labels: some View {
        VStack(spacing: Self.spacing) {
            Color.clear.frame(height: Self.rulerHeight)
            Image(systemName: "film")
                .frame(height: Self.clipHeight)
                .help(L("Recording"))
            ForEach(tracks) { track in
                Image(systemName: track.symbol)
                    .frame(height: track.height)
                    .help(track.help)
                    .accessibilityLabel(track.help)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func content(width: CGFloat, pps: CGFloat, duration: Double) -> some View {
        let time = { (position: CGFloat) -> Double in min(duration, max(0, Double(position / pps))) }
        VStack(alignment: .leading, spacing: Self.spacing) {
            ruler(width: width, duration: duration, pps: pps)
                .frame(width: width, height: Self.rulerHeight)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in model.seek(toSource: time(value.location.x)) })
            clipTrack(width: width, pps: pps, time: time)
            ForEach(tracks) { track in
                trackView(track.kind, width: width, pps: pps)
                    .frame(width: width, height: track.height, alignment: .topLeading)
            }
        }
    }

    // MARK: - Ruler

    private func ruler(width: CGFloat, duration: Double, pps: CGFloat) -> some View {
        let step = Self.tickStep(pointsPerSecond: pps)
        return Canvas { context, size in
            var t = 0.0
            while t <= duration {
                let position = CGFloat(t) * pps
                context.fill(Path(CGRect(x: position, y: size.height - 5, width: 1, height: 5)), with: .color(.secondary))
                let label = step < 1 ? timecode(t) : timecode(t).replacingOccurrences(of: ".0", with: "")
                context.draw(Text(label).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: position + 3, y: 5), anchor: .leading)
                t += step
            }
        }
    }

    private static func tickStep(pointsPerSecond: CGFloat) -> Double {
        let target = Double(90 / max(0.001, pointsPerSecond))
        return [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300].first { $0 >= target } ?? 600
    }

    // MARK: - Clip

    private func clipTrack(width: CGFloat, pps: CGFloat, time: @escaping (CGFloat) -> Double) -> some View {
        let x = { (seconds: Double) -> CGFloat in CGFloat(seconds) * pps }
        let height = Self.clipHeight
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width / CGFloat(max(1, model.thumbnails.count)), height: height)
                        .clipped()
                }
            }
            .frame(width: width, height: height, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            if !model.waveform.isEmpty {
                Canvas { context, size in
                    let barWidth = size.width / CGFloat(model.waveform.count)
                    for (index, peak) in model.waveform.enumerated() {
                        let barHeight = CGFloat(peak) * 18
                        context.fill(
                            Path(CGRect(x: CGFloat(index) * barWidth, y: size.height - barHeight, width: max(1, barWidth - 0.5), height: barHeight)),
                            with: .color(.white.opacity(0.75)))
                    }
                }
                .frame(width: width, height: height)
                .allowsHitTesting(false)
            }
            // Dim what is trimmed or cut.
            let trimEnd = model.edit.trimEnd ?? model.duration
            dimmed(from: 0, to: model.edit.trimStart, x: x)
            dimmed(from: trimEnd, to: model.duration, x: x)
            ForEach(model.edit.cuts, id: \.lowerBound) { cut in
                ZStack {
                    dimmed(from: cut.lowerBound, to: cut.upperBound, x: x, offset: false)
                    Button {
                        model.restoreCut(cut)
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .help(L("Restore this part"))
                }
                .frame(width: max(2, x(cut.upperBound) - x(cut.lowerBound)), height: height)
                .offset(x: x(cut.lowerBound))
            }
            if let selection = model.selection {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .frame(width: max(2, x(selection.upperBound) - x(selection.lowerBound)), height: height)
                    .offset(x: x(selection.lowerBound))
                    .allowsHitTesting(false)
            }
            trimHandle(at: model.edit.trimStart, pps: pps, isStart: true)
            trimHandle(at: trimEnd, pps: pps, isStart: false)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let start = dragStart ?? time(value.startLocation.x)
                    dragStart = start
                    let current = model.snapped(time(value.location.x), tolerance: Double(6 / pps), excluding: nil)
                    if abs(value.translation.width) > 3 {
                        model.selection = min(start, current)...max(start, current)
                    }
                }
                .onEnded { value in
                    if abs(value.translation.width) <= 3 {
                        model.selection = nil
                        model.selectedItem = nil
                        model.seek(toSource: time(value.location.x))
                    }
                    dragStart = nil
                }
        )
        .help(L("Click to move the playhead; drag to select a part to cut, speed up or caption"))
    }

    private func dimmed(from start: Double, to end: Double, x: (Double) -> CGFloat, offset: Bool = true) -> some View {
        Rectangle()
            .fill(Color.black.opacity(0.6))
            .frame(width: max(0, x(end) - x(start)), height: Self.clipHeight)
            .offset(x: offset ? x(start) : 0)
            .allowsHitTesting(false)
    }

    private func trimHandle(at value: Double, pps: CGFloat, isStart: Bool) -> some View {
        TrimHandle(model: model, value: value, pps: pps, isStart: isStart)
    }

    // MARK: - Tracks

    @ViewBuilder
    private func trackView(_ kind: Track.Kind, width: CGFloat, pps: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.primary.opacity(0.05))
                .frame(width: width, height: kind == .chapters ? Self.chapterHeight : Self.trackHeight)
                .onTapGesture(count: 1) { model.selectedItem = nil }
            switch kind {
            case .zoom:
                if model.edit.zoomSegments.isEmpty { hint(L("No zooms — add one at the playhead or let the inspector suggest them")) }
                ForEach(model.edit.zoomSegments) { segment in
                    TimelineBlock(
                        model: model, item: .zoom(segment.id), start: segment.start, end: segment.end, pps: pps, color: .accentColor,
                        symbol: nil, label: String(format: "%.1f×", segment.scale))
                }
            case .camera:
                if model.edit.cameraSegments.isEmpty { hint(L("The camera shows as a bubble — add a layout change at the playhead")) }
                ForEach(model.edit.cameraSegments) { segment in
                    TimelineBlock(
                        model: model, item: .camera(segment.id), start: segment.start, end: segment.end, pps: pps, color: .purple,
                        symbol: segment.arrangement.symbolName, label: segment.arrangement.title)
                }
            case .speed:
                if model.edit.speedSegments.isEmpty { hint(L("Normal speed — select a part and speed it up, or speed up pauses")) }
                ForEach(model.edit.speedSegments) { segment in
                    TimelineBlock(
                        model: model, item: .speed(segment.id), start: segment.start, end: segment.end, pps: pps,
                        color: segment.rate > 1 ? .orange : .teal, symbol: segment.rate > 1 ? "hare.fill" : "tortoise.fill",
                        label: Self.rateLabel(segment.rate))
                }
            case .overlays:
                if model.edit.overlays.isEmpty { hint(L("No overlays — draw arrows, boxes and text over the video")) }
                ForEach(model.edit.overlays) { overlay in
                    TimelineBlock(
                        model: model, item: .overlay(overlay.id), start: overlay.start, end: overlay.end, pps: pps, color: .pink,
                        symbol: "pencil.tip", label: Self.overlayLabel(overlay)
                    ) {
                        model.editOverlay(overlay.id)
                    }
                }
            case .captions:
                if model.edit.captions.isEmpty { hint(L("No captions — generate them from your voice in the inspector")) }
                ForEach(model.edit.captions) { caption in
                    TimelineBlock(
                        model: model, item: .caption(caption.id), start: caption.start, end: caption.end, pps: pps, color: .gray,
                        symbol: nil, label: caption.text.replacingOccurrences(of: "\n", with: " "))
                }
            case .chapters:
                ForEach(model.edit.chapters) { chapter in
                    ChapterFlag(model: model, chapter: chapter, pps: pps)
                }
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, 8)
            .frame(height: Self.trackHeight)
            .allowsHitTesting(false)
    }

    static func rateLabel(_ rate: Double) -> String {
        rate == rate.rounded() ? String(format: "%.0f×", rate) : String(format: "%.1f×", rate)
    }

    static func overlayLabel(_ overlay: VideoOverlay) -> String {
        for annotation in overlay.annotations {
            if case .text(_, let string) = annotation.shape, !string.isEmpty { return string }
        }
        return LF("%lld annotations", overlay.annotations.count)
    }
}

// MARK: - Pieces

private struct TrimHandle: View {
    @Bindable var model: RecordingEditorModel
    var value: Double
    var pps: CGFloat
    var isStart: Bool
    @State private var original: Double?

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.yellow)
            .frame(width: 8, height: StudioTimeline.clipHeight)
            .overlay(Capsule().fill(Color.black.opacity(0.5)).frame(width: 2, height: 18))
            .offset(x: isStart ? CGFloat(value) * pps : CGFloat(value) * pps - 8)
            .gesture(
                DragGesture()
                    .onChanged { drag in
                        let base = original ?? value
                        original = base
                        // The trims are not snap targets for themselves, or a handle would stick to where it just was.
                        let t = model.snapped(
                            base + Double(drag.translation.width / pps), tolerance: Double(6 / pps), excluding: nil, includingTrims: false)
                        if isStart { model.setTrim(start: t) } else { model.setTrim(end: t) }
                    }
                    .onEnded { _ in original = nil }
            )
            .resizeCursor()
            .help(isStart ? L("Drag to trim the start") : L("Drag to trim the end"))
            .accessibilityLabel(isStart ? L("Trim start") : L("Trim end"))
    }
}

/// A block on a timeline track that can be selected, moved and resized; edges snap to nearby edges.
private struct TimelineBlock: View {
    @Bindable var model: RecordingEditorModel
    var item: TimelineItem
    var start: Double
    var end: Double
    var pps: CGFloat
    var color: Color
    var symbol: String?
    var label: String
    var onOpen: (() -> Void)?
    @State private var original: (start: Double, end: Double)?

    var body: some View {
        let isSelected = model.selectedItem == item
        let width = max(10, CGFloat(end - start) * pps)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5)
                .fill(color.opacity(isSelected ? 0.95 : 0.6))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5))
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
                Text(label)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(width: width, alignment: width > 60 ? .leading : .center)
            .clipped()
            HStack(spacing: 0) {
                edge(isStart: true)
                Spacer(minLength: 0)
                edge(isStart: false)
            }
        }
        .frame(width: width, height: StudioTimeline.trackHeight - 2)
        .offset(x: CGFloat(start) * pps, y: 1)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let base = original ?? (start, end)
                    original = base
                    let length = base.end - base.start
                    let delta = Double(drag.translation.width / pps)
                    let tolerance = Double(6 / pps)
                    // Snap whichever edge is closer to a target.
                    let snappedStart = model.snapped(base.start + delta, tolerance: tolerance, excluding: item)
                    let snappedEnd = model.snapped(base.end + delta, tolerance: tolerance, excluding: item)
                    let newStart: Double
                    if snappedStart != base.start + delta {
                        newStart = snappedStart
                    } else if snappedEnd != base.end + delta {
                        newStart = snappedEnd - length
                    } else {
                        newStart = base.start + delta
                    }
                    let clamped = min(max(0, newStart), model.duration - length)
                    model.selectedItem = item
                    model.setRange(of: item, start: clamped, end: clamped + length)
                }
                .onEnded { _ in original = nil }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen?() })
        .simultaneousGesture(TapGesture(count: 1).onEnded { model.selectedItem = item })
        .contextMenu {
            if let onOpen { Button(L("Edit…"), action: onOpen) }
            Button(L("Move Playhead Here")) { model.seek(toSource: start) }
            Divider()
            Button(L("Delete"), role: .destructive) {
                model.selectedItem = item
                model.deleteSelectedItem()
            }
        }
        .help(L("Drag to move; drag the edges to change the length"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private func edge(isStart: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: 7)
            .resizeCursor()
            .gesture(
                DragGesture()
                    .onChanged { drag in
                        let base = original ?? (start, end)
                        original = base
                        let tolerance = Double(6 / pps)
                        let minimum = RecordingEditorModel.minimumLength(of: item)
                        model.selectedItem = item
                        if isStart {
                            let t = model.snapped(base.start + Double(drag.translation.width / pps), tolerance: tolerance, excluding: item)
                            model.setRange(of: item, start: min(t, base.end - minimum), end: base.end)
                        } else {
                            let t = model.snapped(base.end + Double(drag.translation.width / pps), tolerance: tolerance, excluding: item)
                            model.setRange(of: item, start: base.start, end: max(t, base.start + minimum))
                        }
                    }
                    .onEnded { _ in original = nil }
            )
    }
}

private struct ChapterFlag: View {
    @Bindable var model: RecordingEditorModel
    var chapter: Chapter
    var pps: CGFloat
    @State private var original: Double?
    @State private var isRenaming = false
    @State private var draft = ""

    var body: some View {
        let isSelected = model.selectedItem == .chapter(chapter.id)
        HStack(spacing: 3) {
            Image(systemName: "bookmark.fill")
                .font(.system(size: 9))
            Text(chapter.title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .padding(.horizontal, 5)
        .frame(height: StudioTimeline.chapterHeight - 2)
        .background(RoundedRectangle(cornerRadius: 4).fill(isSelected ? Color.green : Color.green.opacity(0.25)))
        .fixedSize()
        .offset(x: CGFloat(chapter.time) * pps, y: 1)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let base = original ?? chapter.time
                    original = base
                    let t = model.snapped(base + Double(drag.translation.width / pps), tolerance: Double(6 / pps), excluding: .chapter(chapter.id))
                    model.selectedItem = .chapter(chapter.id)
                    model.setRange(of: .chapter(chapter.id), start: t, end: t)
                }
                .onEnded { _ in original = nil }
        )
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                draft = chapter.title
                isRenaming = true
            }
        )
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                model.selectedItem = .chapter(chapter.id)
                model.seek(toSource: chapter.time)
            }
        )
        .popover(isPresented: $isRenaming) {
            TextField(L("Chapter title"), text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .padding(10)
                .onSubmit {
                    model.renameChapter(chapter.id, to: draft)
                    isRenaming = false
                }
        }
        .contextMenu {
            Button(L("Rename…")) {
                draft = chapter.title
                isRenaming = true
            }
            Button(L("Delete"), role: .destructive) {
                model.selectedItem = .chapter(chapter.id)
                model.deleteSelectedItem()
            }
        }
        .help(L("Drag to move the chapter; double-click to rename it"))
        .accessibilityLabel(LF("Chapter %@", chapter.title))
    }
}

/// Shows the left-right resize cursor while hovering, and restores the cursor even when the view disappears while
/// hovered (for example when its block is deleted).
private struct ResizeCursor: ViewModifier {
    @State private var isPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside, !isPushed {
                    NSCursor.resizeLeftRight.push()
                    isPushed = true
                } else if !inside, isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
            .onDisappear {
                if isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
    }
}

extension View {
    fileprivate func resizeCursor() -> some View { modifier(ResizeCursor()) }
}

/// An intro or outro card on the timeline: click to select it and show it in the preview.
private struct CardTile: View {
    @Bindable var model: RecordingEditorModel
    var isIntro: Bool

    var body: some View {
        let card = isIntro ? model.edit.intro : model.edit.outro
        let isSelected = model.selectedItem == (isIntro ? .intro : .outro)
        let name = isIntro ? L("Intro") : L("Outro")
        VStack(spacing: 2) {
            Image(systemName: isIntro ? "text.below.photo" : "text.below.photo.fill")
                .font(.system(size: 13))
            Text(name)
                .font(.system(size: 10, weight: .semibold))
            Text(verbatim: String(format: "%.1f s", card.effectiveDuration))
                .font(.system(size: 9).monospacedDigit())
                .opacity(0.8)
        }
        .foregroundStyle(.white)
        .frame(width: StudioTimeline.cardWidth, height: StudioTimeline.clipHeight)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.indigo.opacity(isSelected ? 0.95 : 0.7)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { model.selectCard(intro: isIntro) }
        .help(card.title.isEmpty ? name : "\(name): \(card.title)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.title.isEmpty ? name : "\(name): \(card.title)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.selectCard(intro: isIntro) }
    }
}
