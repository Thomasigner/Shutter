import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    let favoritesOnly: Bool

    @Environment(AppModel.self) private var model
    @Environment(NavigationModel.self) private var nav
    @Environment(RecorderStatus.self) private var status
    @AppStorage("library.sort") private var sort: ClipSort = .newest
    @State private var query = ""
    @State private var selection: Set<UUID> = []
    @State private var anchor: UUID?
    @State private var renaming: Clip?
    @State private var renameText = ""
    @State private var pendingDelete: Set<UUID> = []
    @State private var showDeleteConfirm = false
    @FocusState private var gridFocused: Bool

    private var clips: [Clip] {
        model.store.search(query, favoritesOnly: favoritesOnly, sort: sort)
    }

    var body: some View {
        Group {
            if let id = nav.playingClipID, let clip = model.store.clip(id) {
                ClipPlayerView(clip: clip) { nav.playingClipID = nil }
            } else {
                content
            }
        }
        .navigationTitle(favoritesOnly ? "Favorites" : "All Clips")
        .navigationSubtitle(subtitle)
        .alert("Rename Clip", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let clip = renaming { model.library.rename(clip.id, to: renameText) }
                renaming = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleteTitle, isPresented: $showDeleteConfirm) {
            Button("Move to Trash", role: .destructive) {
                let failed = model.library.delete(pendingDelete)
                selection.subtract(pendingDelete)
                if !failed.isEmpty {
                    model.showHUD?(HUDMessage(kind: .error, title: "Couldn't Move to Trash",
                                              detail: failed.joined(separator: ", "), clipID: nil))
                }
            }
        } message: {
            Text("The video files go to the Trash, so you can still recover them from there.")
        }
    }

    @ViewBuilder
    private var content: some View {
        let clips = clips
        Group {
            if clips.isEmpty {
                emptyState
            } else {
                grid(clips)
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search Clips")
        .toolbar { toolbar }
    }

    private func grid(_ clips: [Clip]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 20, alignment: .top)], spacing: 24) {
                ForEach(clips) { clip in
                    ClipCard(clip: clip, isSelected: selection.contains(clip.id), isMissing: model.store.missingIDs.contains(clip.id)) {
                        model.library.toggleFavorite(clip.id)
                    }
                    .onTapGesture(count: 2) { open(clip) }
                    .onTapGesture {
                        select(clip, in: clips)
                        gridFocused = true
                    }
                    .accessibilityAction { open(clip) }
                    .accessibilityAction(named: selection.contains(clip.id) ? "Deselect" : "Select") {
                        if selection.contains(clip.id) { selection.remove(clip.id) } else { selection.insert(clip.id) }
                    }
                    .contextMenu { contextMenu(for: clip) }
                    .draggable(clip.url)
                }
            }
            .padding(20)
        }
        .background {
            Color.clear
                .contentShape(.rect)
                .onTapGesture {
                    selection.removeAll()
                    gridFocused = true
                }
        }
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($gridFocused)
        .onKeyPress(.return) {
            guard selection.count == 1, let clip = clips.first(where: { selection.contains($0.id) }) else { return .ignored }
            open(clip)
            return .handled
        }
        .onKeyPress(.leftArrow) { moveSelection(by: -1, in: clips) }
        .onKeyPress(.rightArrow) { moveSelection(by: 1, in: clips) }
        .onDeleteCommand { confirmDelete(selection) }
    }

    private func moveSelection(by step: Int, in clips: [Clip]) -> KeyPress.Result {
        guard !clips.isEmpty else { return .ignored }
        let current = anchor.flatMap { id in clips.firstIndex { $0.id == id } }
        let next = current.map { min(max($0 + step, 0), clips.count - 1) } ?? 0
        selection = [clips[next].id]
        anchor = clips[next].id
        return .handled
    }

    @ViewBuilder
    private var emptyState: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if favoritesOnly {
            EmptyStateView(symbol: "star", title: "No Favorites Yet",
                           message: "Star a clip to keep it here. Favorites are never removed by automatic cleanup.")
        } else {
            EmptyStateView(
                symbol: "camera.aperture",
                title: "No Clips Yet",
                message: status.isBuffering
                    ? "Shutter is buffering in the background. Press \(model.settings.hotkeys[.saveReplay]?.displayString ?? "your shortcut") to save what just happened."
                    : "Start the replay buffer, then press your shortcut to save what just happened.",
                action: status.isBuffering ? ("Save Clip Now", { model.saveReplay() }) : ("Start Replay Buffer", { model.startRecording() })
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            let selected = selectedClips
            Button {
                let allFavorite = selected.allSatisfy(\.isFavorite)
                model.library.setFavorite(selection, !allFavorite)
            } label: {
                Label("Favorite", systemImage: selected.allSatisfy(\.isFavorite) && !selected.isEmpty ? "star.fill" : "star")
            }
            .disabled(selected.isEmpty)
            .help("Favorite")

            ShareLink(items: selected.map(\.url)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .disabled(selected.isEmpty)
            .help("Share")

            Button(role: .destructive) {
                confirmDelete(selection)
            } label: {
                Label("Move to Trash", systemImage: "trash")
            }
            .disabled(selected.isEmpty)
            .help("Move to Trash")
        }

        ToolbarItem {
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(ClipSort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort clips")
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Button {
                model.saveReplay()
            } label: {
                Label("Save Clip", systemImage: "arrow.counterclockwise.circle.fill")
            }
            .buttonStyle(.glassProminent)
            .disabled(!status.isBuffering)
            .help("Save the last \(Format.bufferLength(model.settings.recording.effectiveClipSeconds))")
        }
    }

    @ViewBuilder
    private func contextMenu(for clip: Clip) -> some View {
        let targets = selection.contains(clip.id) ? selection : [clip.id]
        Button("Play") { open(clip) }
        Button("Edit") { nav.edit(clip.id) }
        Divider()
        Button("Rename…") {
            renameText = clip.name
            renaming = clip
        }
        .disabled(targets.count > 1)
        Button(clip.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            model.library.setFavorite(targets, !clip.isFavorite)
        }
        Divider()
        Button("Show in Finder") { model.library.reveal(targets) }
        ShareLink("Share…", items: targets.compactMap { model.store.clip($0)?.url })
        ForEach(SharePreset.allCases) { preset in
            Button("Copy for \(preset.name)") { model.share(clip, as: preset) }
                .disabled(targets.count > 1 || model.sharer.isBusy)
        }
        Button("Save a Copy…") { saveCopy(clip) }
            .disabled(targets.count > 1)
        Divider()
        Button("Move to Trash", role: .destructive) { confirmDelete(targets) }
    }

    // MARK: Helpers

    private var selectedClips: [Clip] {
        selection.compactMap { model.store.clip($0) }
    }

    private var subtitle: String {
        let all = clips
        let size = all.reduce(Int64(0)) { $0 + $1.fileSize }
        return "\(all.count) \(all.count == 1 ? "clip" : "clips") · \(Format.bytes(size))"
    }

    private var deleteTitle: String {
        pendingDelete.count == 1
            ? "Move “\(model.store.clip(pendingDelete.first!)?.name ?? "clip")” to the Trash?"
            : "Move \(pendingDelete.count) clips to the Trash?"
    }

    private func confirmDelete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        pendingDelete = ids
        showDeleteConfirm = true
    }

    private func open(_ clip: Clip) {
        guard !model.store.missingIDs.contains(clip.id) else { return }
        nav.playingClipID = clip.id
    }

    private func select(_ clip: Clip, in clips: [Clip]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(clip.id) { selection.remove(clip.id) } else { selection.insert(clip.id) }
            anchor = clip.id
        } else if flags.contains(.shift), let anchor, let a = clips.firstIndex(where: { $0.id == anchor }),
                  let b = clips.firstIndex(where: { $0.id == clip.id }) {
            selection = Set(clips[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [clip.id]
            anchor = clip.id
        }
    }

    private func saveCopy(_ clip: Clip) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = clip.url.lastPathComponent
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.copyItem(at: clip.url, to: url)
        } catch {
            model.showHUD?(HUDMessage(kind: .error, title: "Couldn't Save Copy", detail: error.localizedDescription, clipID: nil))
        }
    }
}
