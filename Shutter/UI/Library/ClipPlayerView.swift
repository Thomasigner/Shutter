import AVKit
import SwiftUI

struct ClipPlayerView: View {
    let clip: Clip
    let close: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(NavigationModel.self) private var nav
    @State private var player = AVPlayer()
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            NativePlayerView(player: player)
                .background(.black)
            info
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: close) {
                    Label("Back to Library", systemImage: "chevron.backward")
                }
                .keyboardShortcut(.cancelAction)
                .help("Back to Library")
            }
            ToolbarItemGroup {
                Button {
                    model.library.toggleFavorite(clip.id)
                } label: {
                    Label("Favorite", systemImage: clip.isFavorite ? "star.fill" : "star")
                }
                .help(clip.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                Button {
                    model.library.reveal([clip.id])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help("Show in Finder")
                Menu {
                    ForEach(SharePreset.allCases) { preset in
                        Button("Copy for \(preset.name)") { model.share(clip, as: preset) }
                            .disabled(model.sharer.isBusy)
                    }
                    Divider()
                    ShareLink("Share…", item: clip.url)
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .help("Share")
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button {
                    player.pause()
                    nav.edit(clip.id)
                } label: {
                    Label("Edit", systemImage: "timeline.selection")
                }
                .buttonStyle(.glassProminent)
                .help("Open in the Editor")
            }
        }
        .onAppear {
            name = clip.name
            player.replaceCurrentItem(with: AVPlayerItem(url: clip.url))
            player.play()
        }
        .onDisappear { player.pause() }
        .onChange(of: clip.id) {
            name = clip.name
            player.replaceCurrentItem(with: AVPlayerItem(url: clip.url))
        }
    }

    private var info: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .focused($nameFocused)
                .onSubmit { commitName() }
                .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                .frame(maxWidth: 420, alignment: .leading)
            Spacer()
            Group {
                Label(Format.duration(clip.duration), systemImage: "clock")
                Label("\(clip.resolutionLabel) · \(Int(clip.frameRate.rounded())) fps", systemImage: "rectangle.on.rectangle")
                Label(Format.bytes(clip.fileSize), systemImage: "internaldrive")
                Label(clip.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    private func commitName() {
        model.library.rename(clip.id, to: name)
        name = model.store.clip(clip.id)?.name ?? name
    }
}

struct NativePlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.showsSharingServiceButton = false
        view.allowsPictureInPicturePlayback = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
