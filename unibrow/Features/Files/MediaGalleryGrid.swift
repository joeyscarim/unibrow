import SwiftUI

/// A Photos-style grid of a folder's images and videos: square, center-cropped
/// tiles edge to edge, oldest first.
/// Pinch to switch between 3 and 5 columns.
struct MediaGalleryGrid: View {
    @EnvironmentObject private var smbStore: SMBStore

    let items: [SMBItem]
    let onSelect: (SMBItem) -> Void

    @State private var columnCount = 3

    private var mediaItems: [SMBItem] {
        items
            .filter { !$0.isDirectory && (smbStore.isImageFile($0.name) || smbStore.isVideoFile($0.name)) }
            .sorted { lhs, rhs in
                switch (lhs.modificationDate, rhs.modificationDate) {
                case let (l?, r?) where l != r: l < r
                default: lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
    }

    var body: some View {
        let media = mediaItems
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: columnCount)

        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(media) { item in
                    Button {
                        onSelect(item)
                    } label: {
                        GalleryTile(item: item, isVideo: smbStore.isVideoFile(item.name))
                    }
                    .buttonStyle(.plain)
                }
            }

            summary(for: media)
                .padding(.vertical, 20)
                // Leave room so the last row isn't hidden under the floating button.
                .padding(.bottom, 60)
        }
        .animation(.snappy, value: columnCount)
        .gesture(
            MagnifyGesture()
                .onEnded { value in
                    if value.magnification < 0.85 {
                        columnCount = 5
                    } else if value.magnification > 1.15 {
                        columnCount = 3
                    }
                }
        )
    }

    private func summary(for media: [SMBItem]) -> some View {
        let videos = media.filter { smbStore.isVideoFile($0.name) }.count
        let photos = media.count - videos
        var parts: [String] = []
        if photos > 0 { parts.append(photos == 1 ? "1 Photo" : "\(photos.formatted()) Photos") }
        if videos > 0 { parts.append(videos == 1 ? "1 Video" : "\(videos.formatted()) Videos") }

        return Text(parts.joined(separator: ", "))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }
}

/// One square, center-cropped thumbnail. Loads its thumbnail when it scrolls into view.
private struct GalleryTile: View {
    @EnvironmentObject private var smbStore: SMBStore

    let item: SMBItem
    let isVideo: Bool

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = smbStore.thumbnail(for: item) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isVideo {
                    Image(systemName: "play.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .padding(5)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityLabel(item.name)
            .accessibilityAddTraits(.isButton)
            .task(id: item.id) {
                await smbStore.loadThumbnail(for: item)
            }
    }
}

/// The floating bottom-right button that flips a folder between its normal view and the gallery.
struct GalleryToggleButton: View {
    @Binding var isGallery: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) {
                isGallery.toggle()
            }
        } label: {
            Image(systemName: isGallery ? "folder" : "photo.on.rectangle")
                .font(.title3.weight(.medium))
                .frame(width: 52, height: 52)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(isGallery ? "Show Files" : "Show Gallery")
    }
}
