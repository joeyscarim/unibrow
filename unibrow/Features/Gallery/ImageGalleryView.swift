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
///
/// Every gesture here is UIKit's, so they hand off to the scroll view the way
/// they do in Photos: zooming and moving around a photo is its own scroll view,
/// and pulling down only starts on a downward drag. (SwiftUI drag gestures on
/// the pages stopped the pages from swiping.)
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
    /// Whether the photo on screen is zoomed in. Swiping is off while it is,
    /// so dragging moves around the photo instead.
    @State private var isZoomed = false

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
            .gesture(
                PullDownGesture(
                    isEnabled: !isZoomed,
                    onChanged: onDismissDrag,
                    onEnded: onDismissDragEnded
                )
            )
            .onAppear {
                guard items.indices.contains(selectedIndex) else { return }
                let id = items[selectedIndex].id
                position = id
                proxy.scrollTo(id, anchor: .leading)
            }
            .onChange(of: position) { _, id in
                guard let id, let index = items.firstIndex(where: { $0.id == id }), index != selectedIndex else { return }
                selectedIndex = index
                isZoomed = false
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
            ZoomableImageView(image: image) { zoomed in
                if index == selectedIndex {
                    isZoomed = zoomed
                }
            }
        } else {
            LoadingPhotoView(
                entry: smbStore.thumbnails.entry(for: item),
                failed: failedPaths.contains(item.path)
            )
        }
    }
}

/// Pulling down to close the gallery. It only starts on a mostly downward drag,
/// so sideways swipes are left to the pages.
private struct PullDownGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (_ translation: CGFloat, _ predicted: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = max(recognizer.translation(in: recognizer.view).y, 0)
        switch recognizer.state {
        case .changed:
            onChanged(translation)
        case .ended, .cancelled, .failed:
            // Where a flick would carry it, like SwiftUI's predicted end.
            let velocity = recognizer.velocity(in: recognizer.view).y
            onEnded(translation, translation + velocity * 0.25)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.y > 0 && velocity.y > abs(velocity.x)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// A photo that's still downloading: its thumbnail if there is one, or a note
/// if it couldn't be opened. Most photos open almost at once, so the spinner
/// only shows for one that's still loading after a second, instead of flashing.
private struct LoadingPhotoView: View {
    let entry: ThumbnailEntry
    let failed: Bool

    @State private var isSlow = false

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
            } else if isSlow {
                ProgressView()
                    .tint(.white)
                    .controlSize(.large)
            }
        }
        .contentShape(Rectangle())
        .task {
            try? await Task.sleep(for: .seconds(1))
            isSlow = true
        }
    }
}

/// A photo you can pinch, double-tap and drag around, in its own UIKit scroll
/// view. At normal size it can't scroll, so swipes go to the pages around it.
private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    let onZoomChange: (Bool) -> Void

    func makeUIView(context: Context) -> ZoomingImageScrollView {
        let view = ZoomingImageScrollView()
        view.onZoomChange = onZoomChange
        view.image = image
        return view
    }

    func updateUIView(_ view: ZoomingImageScrollView, context: Context) {
        view.onZoomChange = onZoomChange
        if view.image !== image {
            view.image = image
        }
    }
}

final class ZoomingImageScrollView: UIScrollView, UIScrollViewDelegate {
    var onZoomChange: ((Bool) -> Void)?

    var image: UIImage? {
        get { imageView.image }
        set {
            imageView.image = newValue
            fittedSize = .zero
            setNeedsLayout()
        }
    }

    private let imageView = UIImageView()
    /// The size the photo was last fitted to, so it's refitted after rotating.
    private var fittedSize: CGSize = .zero
    private var wasZoomed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .black
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fittedSize {
            fitImage()
        }
        centerImage()
    }

    /// Sizes the photo to fit the screen at normal zoom.
    private func fitImage() {
        guard let image = imageView.image, bounds.width > 0, bounds.height > 0,
              image.size.width > 0, image.size.height > 0
        else { return }
        fittedSize = bounds.size
        zoomScale = 1
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        reportZoom()
    }

    /// Keeps the photo in the middle while it's smaller than the screen.
    private func centerImage() {
        var frame = imageView.frame
        frame.origin.x = frame.width < bounds.width ? (bounds.width - frame.width) / 2 : 0
        frame.origin.y = frame.height < bounds.height ? (bounds.height - frame.height) / 2 : 0
        imageView.frame = frame
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = recognizer.location(in: imageView)
            let scale: CGFloat = 2.5
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
            zoom(to: rect, animated: true)
        }
    }

    private func reportZoom() {
        let zoomed = zoomScale > minimumZoomScale + 0.01
        guard zoomed != wasZoomed else { return }
        wasZoomed = zoomed
        onZoomChange?(zoomed)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
        reportZoom()
    }
}
