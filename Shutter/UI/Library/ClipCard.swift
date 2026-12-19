import SwiftUI

struct ClipCard: View {
    let clip: Clip
    let isSelected: Bool
    let isMissing: Bool
    let toggleFavorite: () -> Void

    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(metadata)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .task(id: clip.thumbnailPath) {
            guard let path = clip.thumbnailPath else { return }
            image = await ThumbnailCache.shared.load(path)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(clip.name), \(Format.duration(clip.duration))\(clip.isFavorite ? ", favorite" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var thumbnail: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if !isMissing {
                Image(systemName: "film")
                    .font(.title)
                    .foregroundStyle(.tertiary)
            }
            if isMissing {
                Rectangle().fill(.black.opacity(0.55))
                Label("File Missing", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(alignment: .bottomTrailing) {
            Text(Format.duration(clip.duration))
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.black.opacity(0.6), in: .capsule)
                .foregroundStyle(.white)
                .padding(7)
        }
        .overlay(alignment: .topLeading) {
            if clip.hasEdits || clip.exportedFrom != nil {
                Image(systemName: clip.exportedFrom != nil ? "square.and.arrow.up.fill" : "timeline.selection")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.6), in: .circle)
                    .padding(7)
                    .help(clip.exportedFrom != nil ? "Exported from the editor" : "Has edits")
            }
        }
        .overlay(alignment: .topTrailing) {
            if clip.isFavorite || hovering {
                Button(action: toggleFavorite) {
                    Image(systemName: clip.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(clip.isFavorite ? .yellow : .white)
                        .padding(6)
                        .background(.black.opacity(0.5), in: .circle)
                }
                .buttonStyle(.plain)
                .padding(6)
                .help(clip.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                .transition(.opacity)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor : .primary.opacity(hovering ? 0.18 : 0.06),
                              lineWidth: isSelected ? 3 : 1)
        }
        .shadow(color: .black.opacity(hovering ? 0.18 : 0.08), radius: hovering ? 8 : 3, y: hovering ? 4 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private var metadata: String {
        let date = clip.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        var text = "\(date) · \(clip.shortResolutionLabel) · \(Int(clip.frameRate.rounded())) fps"
        if let count = clip.markers?.count, count > 0 {
            text += " · \(count) \(count == 1 ? "marker" : "markers")"
        }
        return text
    }
}
