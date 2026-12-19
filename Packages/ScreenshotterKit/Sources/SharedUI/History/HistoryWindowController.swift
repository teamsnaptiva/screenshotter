import AppKit
import ExportKit
import SettingsKit
import SwiftUI

/// Actions the history window can trigger.
public struct HistoryActions {
    /// Copies a screenshot's image, or a recording's file.
    public var copy: (HistoryItem) -> Void
    /// Opens a screenshot in the editor, or a recording in the recording editor.
    public var edit: (HistoryItem) -> Void
    public var pin: (HistoryItem) -> Void
    public var copyText: (HistoryItem) -> Void
    /// Plays a recording in the default movie player.
    public var play: (HistoryItem) -> Void

    public init(
        copy: @escaping (HistoryItem) -> Void, edit: @escaping (HistoryItem) -> Void, pin: @escaping (HistoryItem) -> Void,
        copyText: @escaping (HistoryItem) -> Void, play: @escaping (HistoryItem) -> Void
    ) {
        self.copy = copy
        self.edit = edit
        self.pin = pin
        self.copyText = copyText
        self.play = play
    }
}

/// Window showing the local capture history.
@MainActor
public final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    public init(store: HistoryStore, actions: HistoryActions) {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L("Capture History")
        window.minSize = CGSize(width: 520, height: 380)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        super.init(window: window)
        let hosting = NSHostingController(rootView: HistoryView(store: store, actions: actions))
        hosting.sceneBridgingOptions = [.toolbars]
        // Keep the window size chosen below instead of shrinking to the content's ideal size.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(CGSize(width: 880, height: 620))
        window.center()
        window.setFrameAutosaveName("HistoryWindow")
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct HistoryView: View {
    let store: HistoryStore
    let actions: HistoryActions
    @State private var query = ""
    @State private var selection: Set<UUID> = []
    @State private var confirmClear = false

    private var items: [HistoryItem] { store.search(query) }

    var body: some View {
        Group {
            if store.items.isEmpty {
                ContentUnavailableView(
                    L("No Captures Yet"), systemImage: "photo.on.rectangle.angled",
                    description: Text(L("Your screenshots and recordings appear here. They are stored only on this Mac.")))
            } else if items.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 16)], spacing: 16) {
                        ForEach(items) { item in
                            HistoryCell(item: item, store: store, isSelected: selection.contains(item.id))
                                .onTapGesture(count: 2) { open(item) }
                                .simultaneousGesture(
                                    TapGesture().onEnded {
                                        if NSEvent.modifierFlags.contains(.command) {
                                            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                                        } else {
                                            selection = [item.id]
                                        }
                                    }
                                )
                                .contextMenu { contextMenu(for: item) }
                                .onDrag { dragProvider(for: item) }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: Text(L("Search text in captures")))
        .toolbar {
            ToolbarItemGroup {
                Button {
                    if let item = firstSelected { actions.copy(item) }
                } label: {
                    Label(L("Copy"), systemImage: "doc.on.doc")
                }
                .disabled(firstSelected == nil)
                .help(L("Copy"))
                Button {
                    if let item = firstSelected { actions.edit(item) }
                } label: {
                    Label(L("Edit"), systemImage: "pencil.tip.crop.circle")
                }
                .disabled(firstSelected == nil)
                .help(L("Open in Editor"))
                Button {
                    deleteSelected()
                } label: {
                    Label(L("Delete"), systemImage: "trash")
                }
                .disabled(selection.isEmpty)
                .help(L("Delete"))
                Menu {
                    Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([store.directory]) }
                    Divider()
                    Button(L("Clear History…"), role: .destructive) { confirmClear = true }
                } label: {
                    Label(L("More"), systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog(L("Clear the entire capture history?"), isPresented: $confirmClear) {
            Button(L("Clear History"), role: .destructive) {
                store.removeAll()
                selection.removeAll()
            }
        } message: {
            Text(L("Files you saved elsewhere are not affected."))
        }
        .onDeleteCommand { deleteSelected() }
        .frame(minWidth: 520, minHeight: 380)
    }

    private var firstSelected: HistoryItem? {
        items.first { selection.contains($0.id) }
    }

    private func deleteSelected() {
        store.remove(selection)
        selection.removeAll()
    }

    /// Double-click: screenshots open in the editor, movies play, studio projects open in the recording editor.
    private func open(_ item: HistoryItem) {
        switch item.mediaKind {
        case .image: actions.edit(item)
        case .video: if item.fileExists { actions.play(item) }
        case .studioProject: if item.fileExists { actions.edit(item) }
        }
    }

    private func dragProvider(for item: HistoryItem) -> NSItemProvider {
        if item.isRecording {
            guard item.fileExists, let url = item.savedFileURL else { return NSItemProvider() }
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
        }
        return NSItemProvider(contentsOf: item.savedFileURL ?? store.imageURL(for: item.id)) ?? NSItemProvider()
    }

    @ViewBuilder
    private func contextMenu(for item: HistoryItem) -> some View {
        if item.isRecording {
            if item.fileExists {
                if item.mediaKind == .video {
                    Button(L("Play")) { actions.play(item) }
                    Button(L("Copy")) { actions.copy(item) }
                }
                Button(L("Open in Recording Editor")) { actions.edit(item) }
            }
        } else {
            Button(L("Copy")) { actions.copy(item) }
            Button(L("Open in Editor")) { actions.edit(item) }
            Button(L("Pin to Screen")) { actions.pin(item) }
            Button(L("Copy Text")) { actions.copyText(item) }
        }
        if let url = item.savedFileURL, FileManager.default.fileExists(atPath: url.path) {
            Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button(L("Delete"), role: .destructive) {
            store.remove([item.id])
            selection.remove(item.id)
        }
    }
}

private struct HistoryCell: View {
    let item: HistoryItem
    let store: HistoryStore
    let isSelected: Bool
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(6)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 140)
            .overlay(alignment: .bottomLeading) {
                if item.isRecording {
                    Label(recordingBadge, systemImage: item.mediaKind == .studioProject ? "film.stack" : "play.fill")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .padding(10)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isSelected ? 3 : 0.5)
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(verbatim: "\(item.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(item.pixelWidth)×\(item.pixelHeight)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .task(id: item.id) { await loadThumbnail() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var title: String {
        if item.isRecording, !item.fileExists { return L("Recording (file missing)") }
        return item.sourceApplication ?? (item.isRecording ? L("Recording") : L("Screenshot"))
    }

    private var recordingBadge: String {
        let total = Int((item.duration ?? 0).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func loadThumbnail() async {
        let url = store.thumbnailURL(for: item.id)
        let fallback = store.imageURL(for: item.id)
        // Files may still be in the middle of being written right after a capture.
        for _ in 0..<10 {
            let data = await Task.detached(priority: .utility) { () -> Data? in
                (try? Data(contentsOf: url)) ?? (try? Data(contentsOf: fallback))
            }.value
            if let data, let image = NSImage(data: data) {
                thumbnail = image
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
}
