import AVFoundation
import SwiftUI

struct EditorContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationModel.self) private var nav

    var body: some View {
        if let id = nav.editingClipID, let clip = model.store.clip(id), !model.store.missingIDs.contains(id) {
            EditorView(clip: clip)
                .id(clip.id)
        } else {
            ClipPicker()
                .navigationTitle("Editor")
        }
    }
}

/// Shown in the Editor section when no clip is open.
private struct ClipPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationModel.self) private var nav

    var body: some View {
        let clips = ClipSort.newest.sorted(model.store.clips.filter { !model.store.missingIDs.contains($0.id) })
        if clips.isEmpty {
            EmptyStateView(symbol: "timeline.selection", title: "Nothing to Edit",
                           message: "Save a clip first. Clips you save show up here, ready to trim, crop and caption.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Choose a clip to edit")
                        .font(.title2.weight(.semibold))
                    Text("Edits never change the original. Export creates a new file.")
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 18, alignment: .top)], spacing: 20) {
                        ForEach(clips.prefix(60)) { clip in
                            ClipCard(clip: clip, isSelected: false, isMissing: false) {
                                model.library.toggleFavorite(clip.id)
                            }
                            .onTapGesture { nav.edit(clip.id) }
                        }
                    }
                }
                .padding(24)
            }
        }
    }
}

struct EditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationModel.self) private var nav
    @State private var editor: EditorModel
    @State private var showInspector = true
    @State private var showExport = false
    @FocusState private var focused: Bool

    init(clip: Clip) {
        _editor = State(initialValue: EditorModel(clip: clip))
    }

    var body: some View {
        VStack(spacing: 0) {
            canvas
            Divider()
            VStack(spacing: 10) {
                TransportBar(editor: editor)
                TimelineView(editor: editor)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        .navigationTitle(editor.clipName)
        .navigationSubtitle("\(Format.duration(editor.project.outputDuration)) after edits")
        .inspector(isPresented: $showInspector) {
            EditorInspector(editor: editor)
                .inspectorColumnWidth(min: 270, ideal: 300, max: 380)
        }
        .toolbar { toolbar }
        .sheet(isPresented: $showExport) {
            ExportSheet(editor: editor)
        }
        .task {
            editor.persist = { [library = model.library, id = editor.clipID] project in
                library.saveProject(project, for: id)
            }
            editor.persistMarkers = { [store = model.store, id = editor.clipID] markers in
                store.update(id) { $0.markers = markers.isEmpty ? nil : markers }
            }
            await editor.load()
            focused = true
        }
        .onDisappear { editor.teardown() }
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) {
            guard !isEditingText else { return .ignored }
            editor.togglePlay()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard !isEditingText else { return .ignored }
            editor.step(frames: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard !isEditingText else { return .ignored }
            editor.step(frames: 1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "io")) { press in
            guard !isEditingText else { return .ignored }
            if press.characters == "i" { editor.setStartAtPlayhead() } else { editor.setEndAtPlayhead() }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "m[]")) { press in
            guard !isEditingText else { return .ignored }
            switch press.characters {
            case "m": editor.addMarker()
            case "[": editor.jumpToMarker(forward: false)
            default: editor.jumpToMarker(forward: true)
            }
            return .handled
        }
        .onDeleteCommand {
            guard !isEditingText else { return }
            if editor.tool == .text, let id = editor.selectedTextID {
                editor.removeText(id)
            } else {
                editor.removeSelectedSegment()
            }
        }
    }

    /// Typing in the inspector (text, crop sizes) must not trigger the editor's single-key shortcuts.
    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    private var canvas: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if let error = editor.loadError {
                EmptyStateView(symbol: "exclamationmark.triangle", title: "Can't Open Clip", message: error)
            } else {
                PlayerLayerView(player: editor.player)
                    .aspectRatio(editor.renderSize, contentMode: .fit)
                    .overlay {
                        if let image = editor.scrubImage {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .background(.black)
                        }
                    }
                    .overlay {
                        switch editor.tool {
                        case .crop:
                            CropOverlay(editor: editor)
                        case .text:
                            TextHandlesOverlay(editor: editor)
                        case .trim:
                            EmptyView()
                        }
                    }
                    .clipShape(.rect(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                    .padding(28)
            }
        }
        .frame(minHeight: 280)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                editor.teardown()
                nav.editingClipID = nil
            } label: {
                Label("Close Editor", systemImage: "chevron.backward")
            }
            .help("Close the editor (edits are kept)")
        }

        ToolbarItem(placement: .principal) {
            Picker("Tool", selection: $editor.tool) {
                ForEach(EditorTool.allCases) { tool in
                    Label(tool.title, systemImage: tool.symbol).tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
            .fixedSize()
        }

        ToolbarItemGroup {
            Button(action: editor.undo) { Label("Undo", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z")
                .disabled(!editor.canUndo)
                .help("Undo")
            Button(action: editor.redo) { Label("Redo", systemImage: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!editor.canRedo)
                .help("Redo")
        }

        ToolbarItemGroup {
            Button(action: editor.splitAtPlayhead) { Label("Split", systemImage: "scissors") }
                .keyboardShortcut("b")
                .help("Split at Playhead (⌘B)")
            Button(action: editor.removeSelectedSegment) { Label("Remove Section", systemImage: "rectangle.badge.minus") }
                .disabled(editor.project.segments.count < 2)
                .help("Remove the selected section (⌫)")
        }

        ToolbarItem {
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                .help("Show or hide the inspector")
        }

        ToolbarSpacer(.fixed)

        ToolbarItem {
            Button {
                showExport = true
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut("e")
            .disabled(editor.source == nil)
            .help("Export a new video (⌘E)")
        }
    }
}

struct TransportBar: View {
    let editor: EditorModel

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                Button(action: editor.jumpToStart) { Image(systemName: "backward.end.fill") }
                    .help("Go to Start")
                    .accessibilityLabel("Go to Start")
                Button { editor.step(frames: -1) } label: { Image(systemName: "chevron.backward") }
                    .help("Previous Frame (←)")
                    .accessibilityLabel("Previous Frame")
                Button(action: editor.togglePlay) {
                    Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 28)
                }
                .help(editor.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(editor.isPlaying ? "Pause" : "Play")
                Button { editor.step(frames: 1) } label: { Image(systemName: "chevron.forward") }
                    .help("Next Frame (→)")
                    .accessibilityLabel("Next Frame")
                Button(action: editor.jumpToEnd) { Image(systemName: "forward.end.fill") }
                    .help("Go to End")
                    .accessibilityLabel("Go to End")
            }
            .buttonStyle(.borderless)
            .controlSize(.large)

            Text("\(Format.preciseDuration(editor.outputTime)) / \(Format.preciseDuration(editor.project.outputDuration))")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.primary)

            Spacer()

            if editor.project.segments.count > 1 {
                Text("\(editor.project.segments.count) sections kept")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Source \(Format.preciseDuration(editor.currentSource))")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerNSView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerLayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
