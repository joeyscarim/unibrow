import SwiftUI
import UIKit

/// Full-screen photos you swipe through. Only the photo you're on and the ones
/// either side of it are downloaded and kept: the current one first, then the
/// next, then the previous. Photos further away are let go, so memory and data
/// stay the same however big the folder is.
struct ImageGalleryView: View {
    let smbStore: SMBStore
    let allItems: [SMBItem]
    let selectedItem: SMBItem

    /// Longest side of a photo as shown, in pixels. Covers a 12MP iPhone photo
    /// at full size; bigger ones are scaled down to keep memory in check.
    private nonisolated static let maxPixelSize = 4096

    @Environment(\.dismiss) private var dismiss
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var failedPaths: Set<String> = []
    /// Downloads under way, so swiping back and forth doesn't start one twice.
    @State private var loads: [String: Task<Void, Never>] = [:]
    @State private var selectedIndex: Int

    init(smbStore: SMBStore, allItems: [SMBItem], selectedItem: SMBItem) {
        self.smbStore = smbStore
        self.allItems = allItems
        self.selectedItem = selectedItem
        // Start on the tapped photo, so the first download is the right one.
        let images = allItems.filter { !$0.isDirectory && smbStore.isImageFile($0.name) }
        _selectedIndex = State(initialValue: images.firstIndex { $0.path == selectedItem.path } ?? 0)
    }
    @State private var dismissDragOffset: CGFloat = 0

    private var imageItems: [SMBItem] {
        allItems.filter { !$0.isDirectory && smbStore.isImageFile($0.name) }
    }

    private var safeSelectedIndex: Int {
        guard !imageItems.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), imageItems.count - 1)
    }

    private var currentItem: SMBItem? {
        guard imageItems.indices.contains(safeSelectedIndex) else { return nil }
        return imageItems[safeSelectedIndex]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black
                    .ignoresSafeArea()
                    .opacity(1 - min(dismissDragOffset / 500, 0.55))

                if imageItems.isEmpty {
                    ContentUnavailableView(
                        "No Images",
                        systemImage: "photo",
                        description: Text("There are no images to display.")
                    )
                    .foregroundStyle(.white)
                } else {
                    PagingImageViewer(
                        items: imageItems,
                        selectedIndex: $selectedIndex,
                        loadedImages: loadedImages,
                        failedPaths: failedPaths,
                        smbStore: smbStore,
                        onDismissDrag: { offset in
                            dismissDragOffset = offset
                        },
                        onDismissDragEnded: { translation, predicted in
                            if translation > 120 || predicted > 220 {
                                dismiss()
                            } else {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                    dismissDragOffset = 0
                                }
                            }
                        }
                    )
                    .task(id: safeSelectedIndex) {
                        await loadAround(safeSelectedIndex)
                    }
                    .onDisappear {
                        loads.values.forEach { $0.cancel() }
                        loads.removeAll()
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(currentItem?.name ?? "Image")
                            .foregroundStyle(.white)
                            .font(.headline)
                            .lineLimit(1)

                        Text(imageItems.isEmpty ? "0 of 0" : "\(safeSelectedIndex + 1) of \(imageItems.count)")
                            .foregroundStyle(.white.opacity(0.7))
                            .font(.caption)
                    }
                }
            }
        }
    }

    /// The photos either side of `index`, and `index` itself.
    private func window(around index: Int) -> [Int] {
        [index, index + 1, index - 1].filter { imageItems.indices.contains($0) }
    }

    /// Lets go of photos outside the window, then loads the current photo, the
    /// next and the previous, one after another so the current one isn't
    /// sharing the connection. Swiping again cancels the wait, not a download
    /// still in the window.
    private func loadAround(_ index: Int) async {
        let items = imageItems
        let keep = Set(window(around: index).map { items[$0].path })

        loadedImages = loadedImages.filter { keep.contains($0.key) }
        for (path, task) in loads where !keep.contains(path) {
            task.cancel()
            loads[path] = nil
        }

        for i in window(around: index) {
            if Task.isCancelled { return }
            let item = items[i]
            if loadedImages[item.path] != nil || failedPaths.contains(item.path) { continue }

            let task = loads[item.path] ?? {
                let task = Task { await load(item) }
                loads[item.path] = task
                return task
            }()
            await task.value
        }
    }

    private func load(_ item: SMBItem) async {
        defer { loads[item.path] = nil }
        do {
            let data = try await smbStore.loadFileData(path: item.path)
            let image = await Self.displayImage(from: data)
            guard !Task.isCancelled else { return }
            if let image {
                loadedImages[item.path] = image
            } else {
                failedPaths.insert(item.path)
            }
        } catch {
            if !Task.isCancelled {
                failedPaths.insert(item.path)
            }
        }
    }

    /// Decodes the photo off the main thread, upright and no bigger than
    /// `maxPixelSize`, so swiping to it doesn't stall while it decodes.
    private static func displayImage(from data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) > 0
            else { return nil }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ] as CFDictionary
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            let image = UIImage(cgImage: cgImage)
            return image.preparingForDisplay() ?? image
        }.value
    }
}

/// Swipes between photos with the system's paging, so pages always move side
/// by side. Only pages near the one on screen are made.
private struct PagingImageViewer: View {
    let items: [SMBItem]
    @Binding var selectedIndex: Int
    let loadedImages: [String: UIImage]
    let failedPaths: Set<String>
    let smbStore: SMBStore
    let onDismissDrag: (CGFloat) -> Void
    let onDismissDragEnded: (_ translation: CGFloat, _ predicted: CGFloat) -> Void

    /// The page on screen, as the scroll view sees it.
    @State private var position: SMBItem.ID?
    /// How far the photo on screen is zoomed in. Swiping is off while zoomed,
    /// so dragging moves around the photo instead.
    @State private var currentScale: CGFloat = 1

    private var isZoomed: Bool { currentScale > 1.01 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        page(for: item, at: index)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .clipped()
                            .id(item.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $position)
            .scrollIndicators(.hidden)
            .scrollDisabled(isZoomed)
            .simultaneousGesture(dismissDrag)
            .onAppear {
                guard items.indices.contains(selectedIndex) else { return }
                let id = items[selectedIndex].id
                position = id
                proxy.scrollTo(id, anchor: .leading)
            }
            .onChange(of: position) { _, id in
                guard let id, let index = items.firstIndex(where: { $0.id == id }), index != selectedIndex else { return }
                selectedIndex = index
                currentScale = 1
            }
        }
        .background(Color.black)
    }

    @ViewBuilder
    private func page(for item: SMBItem, at index: Int) -> some View {
        if abs(index - selectedIndex) > 1 {
            // Far from the current photo: nothing to show or load.
            Color.black
        } else if let image = loadedImages[item.path] {
            ZoomablePagedImageView(image: image, currentScale: scaleBinding(for: index))
        } else {
            LoadingPhotoView(
                entry: smbStore.thumbnails.entry(for: item),
                failed: failedPaths.contains(item.path)
            )
        }
    }

    private func scaleBinding(for index: Int) -> Binding<CGFloat> {
        Binding(
            get: { index == selectedIndex ? currentScale : 1 },
            set: { newValue in
                if index == selectedIndex {
                    currentScale = newValue
                }
            }
        )
    }

    /// Pulling down closes the gallery, unless the photo is zoomed in.
    private var dismissDrag: some Gesture {
        DragGesture()
            .onChanged { value in
                guard !isZoomed, isDownward(value.translation) else { return }
                onDismissDrag(value.translation.height)
            }
            .onEnded { value in
                guard !isZoomed else { return }
                if isDownward(value.translation) {
                    onDismissDragEnded(value.translation.height, value.predictedEndTranslation.height)
                } else {
                    onDismissDragEnded(0, 0)
                }
            }
    }

    private func isDownward(_ translation: CGSize) -> Bool {
        translation.height > 0 && translation.height > abs(translation.width)
    }
}

/// A photo that's still downloading: its thumbnail if there is one, with a
/// spinner, or a note if it couldn't be opened.
private struct LoadingPhotoView: View {
    let entry: ThumbnailEntry
    let failed: Bool

    var body: some View {
        ZStack {
            Color.black
            if let thumbnail = entry.image, !entry.isPreview {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .opacity(failed ? 0.4 : 1)
            }
            if failed {
                Label("Couldn't Open Photo", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
            } else {
                ProgressView()
                    .tint(.white)
                    .controlSize(.large)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct ZoomablePagedImageView: View {
    let image: UIImage
    @Binding var currentScale: CGFloat

    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .frame(
                    width: max(proxy.size.width, 1),
                    height: max(proxy.size.height, 1)
                )
                .contentShape(Rectangle())
                .onAppear {
                    currentScale = scale
                }
                .onTapGesture(count: 2) {
                    withAnimation(.spring()) {
                        if scale > 1 {
                            scale = 1
                            baseScale = 1
                            offset = .zero
                            baseOffset = .zero
                        } else {
                            scale = 2
                            baseScale = 2
                        }
                        currentScale = scale
                    }
                }
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(baseScale * value, 1), 5)
                            currentScale = scale
                        }
                        .onEnded { value in
                            baseScale = min(max(baseScale * value, 1), 5)

                            if baseScale <= 1 {
                                withAnimation(.spring()) {
                                    scale = 1
                                    baseScale = 1
                                    offset = .zero
                                    baseOffset = .zero
                                }
                            } else {
                                scale = baseScale
                            }

                            currentScale = scale
                        }
                )
                .simultaneousGesture(
                    // Moves around a zoomed-in photo. Otherwise the drag is the
                    // scroll view's (swiping) or the gallery's (pulling down).
                    DragGesture()
                        .onChanged { value in
                            guard scale > 1.01 else { return }
                            offset = CGSize(
                                width: baseOffset.width + value.translation.width,
                                height: baseOffset.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            guard scale > 1.01 else { return }
                            baseOffset = offset
                        }
                )
                .background(Color.black)
        }
    }
}
