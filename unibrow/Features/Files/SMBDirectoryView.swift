import SwiftUI

struct SMBDirectoryDestination: Hashable {
    let path: String
    let title: String
}

struct SMBDirectoryView: View {
    static let galleryModeKey = "files_gallery_mode"

    @EnvironmentObject private var smbStore: SMBStore
    @Environment(\.appTheme) private var theme
    @Environment(\.filesRootPath) private var rootPath

    let path: String
    let title: String
    @Binding var showGrid: Bool

    @State private var directoryItems: [SMBItem] = []
    @State private var isContentReady = false
    @State private var selectedVideoItem: SMBItem?
    @State private var previewError = ""
    @State private var selectedImageItem: SMBItem?
    @State private var detailsItem: SMBItem?
    @State private var sendItem: SMBItem?
    /// A file being downloaded to open in Quick Look.
    @State private var previewDownload: FilePreviewDownload?
    @State private var previewTask: Task<Void, Never>?
    /// The downloaded file Quick Look is showing. Deleted when it closes.
    @State private var previewFile: PreviewFile?
    /// Files with no known type that turned out not to be text.
    @State private var unpreviewablePaths: Set<String> = []
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    /// Gallery mode stays on once chosen: every folder with photos or videos
    /// opens as a gallery until you switch back to Files.
    @AppStorage(Self.galleryModeKey) private var galleryMode = false
    @AppStorage(FilesBrowsingSettingsView.showBreadcrumbsKey) private var showBreadcrumbs = true

    private let columns = Array(
        repeating: GridItem(.flexible(minimum: 90, maximum: 120), spacing: 12, alignment: .top),
        count: 3
    )

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isContentReady {
                if isGallery {
                    MediaGalleryGrid(
                        items: directoryItems,
                        onSelect: handleTap,
                        onShowInfo: { detailsItem = $0 },
                        onSendTo: { sendItem = $0 },
                        header: showBreadcrumbs ? AnyView(breadcrumbs) : nil,
                        footer: otherItems.isEmpty ? nil : AnyView(galleryOtherItemsList)
                    )
                } else {
                    browserContent
                }
            } else {
                // Carries on from the "connecting" spinner while the folder
                // listing loads, so there's no blank gap in between.
                ProgressView()
                    .accessibilityLabel("Loading")
            }

            if let previewDownload {
                FilePreviewProgressView(download: previewDownload, onCancel: cancelPreview)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: previewDownload == nil)
        .fullScreenCover(item: $previewFile) { file in
            QuickLookPreviewView(file: file)
        }
        .onChange(of: previewFile) { old, _ in
            // Quick Look closed (or moved on): delete the downloaded copy.
            if let old { FilePreview.remove(old.url) }
        }
        .onDisappear(perform: cancelPreview)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsGalleryButton {
                    BottomButtonBar(
                        items: [
                            // Left: flips between the gallery and the normal file view.
                            isGallery
                                ? .init(title: "Files", systemImage: "folder") {
                                    withAnimation(.snappy) { galleryMode = false }
                                }
                                : .init(title: "Gallery", systemImage: "photo.on.rectangle") {
                                    withAnimation(.snappy) { galleryMode = true }
                                },
                            // Right: jump into the gallery and open the first photo.
                            .init(title: "Start", systemImage: "play.fill") {
                                startGallery()
                            },
                        ],
                        background: theme.terminalBarBackground,
                        foreground: theme.terminalForeground
                    )
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isGallery {
                    ToolbarItem(id: "viewMode", placement: .topBarTrailing) {
                        ViewModeToolbarButton(showGrid: $showGrid)
                    }
                }
                if let place = currentPlace {
                    ToolbarItem(id: "favorite", placement: .topBarTrailing) {
                        let isFavorite = favoritesStore.favorite(machineID: place.machineID, placeID: place.placeID, path: path) != nil
                        Button {
                            toggleFavorite(path: path, name: title)
                        } label: {
                            Image(systemName: isFavorite ? "star.fill" : "star")
                        }
                        .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                    }
                }
                if !isGallery {
                    ToolbarItem(id: "newFolder", placement: .topBarTrailing) {
                        Button {
                            newFolderName = ""
                            showingNewFolder = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("New Folder")
                    }
                }
            }
            .alert("New Folder", isPresented: $showingNewFolder) {
                TextField("Name", text: $newFolderName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Create") {
                    Task { await createFolder() }
                }
                Button("Cancel", role: .cancel) { }
            }
            .fullScreenCover(item: $selectedImageItem) { tappedItem in
                ImageGalleryView(
                    smbStore: smbStore,
                    // In the gallery, swipe through photos in the same order as the grid.
                    allItems: isGallery ? galleryItems : directoryItems,
                    selectedItem: tappedItem
                )
            }
            .sheet(item: $sendItem) { item in
                SendToSheet(item: item)
                    .environmentObject(smbStore)
                    .environmentObject(favoritesStore)
                    .environmentObject(machinesStore)
                    .environmentObject(sshPool)
            }
            .sheet(item: $detailsItem) { item in
                let isMedia = smbStore.isImageFile(item.name) || smbStore.isVideoFile(item.name)
                let canPreview = FilePreview.kind(for: item.name) != nil && !unpreviewablePaths.contains(item.path)
                FileDetailsSheet(
                    item: item,
                    server: smbStore.connectionSummary,
                    thumbnail: smbStore.thumbnails.entry(for: item).image,
                    itemCount: item.isDirectory ? smbStore.folderItemCountLabel(for: item.path) : nil,
                    showsCantPreviewNote: !item.isDirectory && !isMedia && !canPreview
                )
            }
            .fullScreenCover(item: $selectedVideoItem) { tappedItem in
                VideoPlayerView(
                    smbStore: smbStore,
                    item: tappedItem,
                    // Autoplay Next goes through the videos in the order shown.
                    playlist: (isGallery ? galleryItems : directoryItems)
                        .filter { !$0.isDirectory && smbStore.isVideoFile($0.name) }
                )
            }
            .task(id: path) {
                await loadDirectory()
            }
            .onChange(of: smbStore.hideHiddenFiles) { _, _ in
                Task {
                    await loadDirectory()
                }
            }
            // Reorders what's already listed; no need to ask the machine again.
            .onChange(of: smbStore.sortOrder) { _, order in
                directoryItems = order.sorted(directoryItems)
            }
            .alert("Error", isPresented: Binding(
                get: { !previewError.isEmpty },
                set: { if !$0 { previewError = "" } }
            )) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(previewError)
            }
    }

    /// The path from the top of the place, as the first row of the folder's
    /// scroll area: there when a folder opens, scrolling away with the files.
    private var breadcrumbs: some View {
        FilesBreadcrumbBar(path: path)
    }

    /// Under the gallery: the folder's subfolders and non-photo files, as a
    /// list, so nothing in the folder is hidden while the gallery is showing.
    private var galleryOtherItemsList: some View {
        let items = otherItems
        return LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                galleryOtherItemRow(for: item)
                if index < items.count - 1 {
                    Divider()
                        .padding(.leading, 68)
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func galleryOtherItemRow(for item: SMBItem) -> some View {
        let row = HStack(spacing: 8) {
            listRowContent(for: item)
            if item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())

        if item.isDirectory {
            NavigationLink(value: SMBDirectoryDestination(path: item.path, title: item.name)) {
                row
            }
            .buttonStyle(.plain)
            .itemContextMenu(for: item, showInfo: { detailsItem = $0 }, sendTo: { sendItem = $0 }, favorite: favoriteMenuAction(for: item))
        } else {
            Button {
                handleTap(on: item)
            } label: {
                row
            }
            .buttonStyle(.plain)
            .itemContextMenu(for: item, showInfo: { detailsItem = $0 }, sendTo: { sendItem = $0 }, favorite: favoriteMenuAction(for: item))
        }
    }

    @ViewBuilder
    private var browserContent: some View {
        if showGrid {
            ScrollView {
                if showBreadcrumbs {
                    breadcrumbs
                }
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(Array(directoryItems.enumerated()), id: \.element.id) { index, item in
                        gridRow(for: item)
                            .onAppear { prefetchThumbnails(around: index, ahead: 12, behind: 6) }
                    }
                }
                .padding(12)
            }
        } else {
            List {
                if showBreadcrumbs {
                    breadcrumbs
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(Array(directoryItems.enumerated()), id: \.element.id) { index, item in
                    listRow(for: item)
                        .onAppear { prefetchThumbnails(around: index, ahead: 10, behind: 5) }
                }
            }
        }
    }

    /// Warms up thumbnails for the files just past (and a few before) the one that appeared.
    private func prefetchThumbnails(around index: Int, ahead: Int, behind: Int) {
        smbStore.thumbnails.prefetch(around: index, in: directoryItems, ahead: ahead, behind: behind)
    }

    // MARK: - Favorites and new folders

    /// The machine and place being browsed, for favorites.
    private var currentPlace: (machineID: UUID, placeID: String)? {
        guard let placeID = smbStore.activePlaceID else { return nil }
        if FilesAppFolder.isFilesAppPlace(placeID) {
            return (FilesAppFolder.machineID, placeID)
        }
        guard let machine = machinesStore.machines.first(where: { $0.place(withID: placeID) != nil })
        else { return nil }
        return (machine.id, placeID)
    }

    private func toggleFavorite(path: String, name: String) {
        guard let place = currentPlace else { return }
        favoritesStore.toggle(machineID: place.machineID, placeID: place.placeID, path: path, name: name)
    }

    /// Star or unstar a folder from its long-press menu.
    private func favoriteMenuAction(for item: SMBItem) -> FavoriteMenuAction? {
        guard item.isDirectory, let place = currentPlace else { return nil }
        let isFavorite = favoritesStore.favorite(machineID: place.machineID, placeID: place.placeID, path: item.path) != nil
        return FavoriteMenuAction(isFavorite: isFavorite) {
            toggleFavorite(path: item.path, name: item.name)
        }
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !name.contains("/") else {
            previewError = "A folder name can't contain “/”."
            return
        }
        do {
            try await smbStore.createFolder(named: name, in: path)
            await loadDirectory()
        } catch {
            previewError = "Couldn't create “\(name)”: \(error.localizedDescription)"
        }
    }

    /// Lists the folder. The first time, the spinner shows until it's ready.
    /// After that (coming back from a subfolder, a photo or a video, which runs
    /// this again) the listing stays up and is refreshed in place, so the
    /// scroll position is kept.
    private func loadDirectory() async {
        let isRefresh = isContentReady

        do {
            let items = try await smbStore.directoryItems(at: path)
            guard !Task.isCancelled else { return }

            await smbStore.loadFolderItemCounts(for: items)
            guard !Task.isCancelled else { return }

            directoryItems = items
            isContentReady = true
        } catch {
            guard !Task.isCancelled else { return }
            // Only happens while leaving, after the place has disconnected.
            if case SMBStoreError.notConnected = error { return }
            // A refresh that fails leaves what's already shown.
            if isRefresh { return }
            previewError = error.localizedDescription
            isContentReady = true
        }
    }

    @ViewBuilder
    private func gridRow(for item: SMBItem) -> some View {
        if item.isDirectory {
            NavigationLink(value: SMBDirectoryDestination(path: item.path, title: item.name)) {
                gridCellContent(for: item)
            }
            .buttonStyle(.plain)
            .itemContextMenu(for: item, showInfo: { detailsItem = $0 }, sendTo: { sendItem = $0 }, favorite: favoriteMenuAction(for: item))
            .task(id: item.id) {
                await smbStore.loadFolderItemCount(for: item)
            }
        } else {
            Button {
                handleTap(on: item)
            } label: {
                gridCellContent(for: item)
            }
            .buttonStyle(.plain)
            .itemContextMenu(for: item, showInfo: { detailsItem = $0 }, sendTo: { sendItem = $0 }, favorite: favoriteMenuAction(for: item))
        }
    }

    @ViewBuilder
    private func listRow(for item: SMBItem) -> some View {
        if item.isDirectory {
            NavigationLink(value: SMBDirectoryDestination(path: item.path, title: item.name)) {
                listRowContent(for: item)
            }
            .itemContextMenu(for: item, showInfo: { detailsItem = $0 }, sendTo: { sendItem = $0 }, favorite: favoriteMenuAction(for: item))
        } else {
            Button {
                handleTap(on: item)
            } label: {
                listRowContent(for: item)
            }
            .buttonStyle(.plain)
            .itemContextMenu(for: item, showInfo: { detailsItem = $0 }, sendTo: { sendItem = $0 }, favorite: favoriteMenuAction(for: item))
        }
    }

    @ViewBuilder
    private func gridCellContent(for item: SMBItem) -> some View {
        VStack(spacing: 12) {
            itemContainer(style: .grid) {
                thumbnailContent(for: item, style: .grid)
            }

            VStack(spacing: 2) {
                Text(item.name)
                    .font(item.isDirectory ? .subheadline : .caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                if item.isDirectory {
                    FolderItemCountLabel(item: item)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func listRowContent(for item: SMBItem) -> some View {
        HStack {
            itemContainer(style: .list) {
                thumbnailContent(for: item, style: .list)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)

                if item.isDirectory {
                    FolderItemCountLabel(item: item)
                } else {
                    Text(item.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
        .task(id: item.id) {
            if item.isDirectory {
                await smbStore.loadFolderItemCount(for: item)
            }
        }
    }

    fileprivate enum ThumbnailStyle {
        case grid
        case list

        var containerWidth: CGFloat {
            switch self {
            case .grid: 100
            case .list: 40
            }
        }

        var containerHeight: CGFloat {
            switch self {
            case .grid: 80
            case .list: 40
            }
        }

        var cornerRadius: CGFloat {
            switch self {
            case .grid: 12
            case .list: 8
            }
        }

        var playButtonSize: CGFloat {
            switch self {
            case .grid: 28
            case .list: 14
            }
        }

        var folderIconSize: CGFloat {
            switch self {
            case .grid: 78
            case .list: 34
            }
        }

        var documentIconSize: CGFloat {
            switch self {
            case .grid: 72
            case .list: 32
            }
        }
    }

    @ViewBuilder
    private func itemContainer<Content: View>(
        style: ThumbnailStyle,
        @ViewBuilder content: () -> Content
    ) -> some View {
        // In the grid, sit icons and thumbnails on the bottom of their box (like
        // the Files app) so every name lands right under its picture, whatever
        // the picture's shape.
        ZStack(alignment: style == .grid ? .bottom : .center) {
            content()
        }
        .frame(width: style.containerWidth, height: style.containerHeight, alignment: style == .grid ? .bottom : .center)
        .frame(maxWidth: style == .grid ? .infinity : nil)
    }

    @ViewBuilder
    private func thumbnailContent(for item: SMBItem, style: ThumbnailStyle) -> some View {
        if item.isDirectory {
            filesAppFolderIcon(for: item, size: style.folderIconSize)

        } else if smbStore.isImageFile(item.name) || smbStore.isVideoFile(item.name) {
            MediaThumbnail(
                entry: smbStore.thumbnails.entry(for: item),
                item: item,
                isVideo: smbStore.isVideoFile(item.name),
                style: style
            )

        } else {
            DocumentIcon(height: style.documentIconSize, fileName: item.name)
        }
    }

    private func filesAppFolderIcon(for item: SMBItem, size: CGFloat) -> some View {
        let count = smbStore.folderItemCounts[item.path]
        let isFull = (count ?? 0) > 0

        return Image(isFull ? "FolderIconFull" : "FolderIconEmpty")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            // The artwork is square with empty space above and below the
            // folder; trim it so the folder sits right on top of its name.
            .padding(.top, -size * 56 / 512)
            .padding(.bottom, -size * 49 / 512)
            .animation(.easeInOut(duration: 0.15), value: isFull)
    }

    /// The gallery button shows in subfolders (not the place's top level) that have photos or videos.
    private var showsGalleryButton: Bool {
        guard isContentReady, path != "/", path != rootPath, !path.isEmpty else { return false }
        return directoryItems.contains { item in
            !item.isDirectory && (smbStore.isImageFile(item.name) || smbStore.isVideoFile(item.name))
        }
    }

    /// Showing the gallery: gallery mode is on and this folder has photos or
    /// videos. Other folders show their files as usual.
    private var isGallery: Bool {
        galleryMode && showsGalleryButton
    }

    private var galleryItems: [SMBItem] {
        MediaGalleryGrid.orderedMedia(in: directoryItems, store: smbStore)
    }

    /// Everything the gallery grid doesn't show (subfolders and other files),
    /// in the file list's order.
    private var otherItems: [SMBItem] {
        directoryItems.filter { item in
            item.isDirectory || !(smbStore.isImageFile(item.name) || smbStore.isVideoFile(item.name))
        }
    }

    /// Switches to the gallery and opens its first photo (or its first video if
    /// the folder has no photos).
    private func startGallery() {
        let media = galleryItems
        guard let first = media.first(where: { smbStore.isImageFile($0.name) }) ?? media.first else { return }
        withAnimation(.snappy) { galleryMode = true }
        handleTap(on: first)
    }

    private func handleTap(on item: SMBItem) {
        if smbStore.isImageFile(item.name) {
            selectedImageItem = item
            return
        }

        if smbStore.isVideoFile(item.name) {
            selectedVideoItem = item
            return
        }

        // Documents, text, audio…: Quick Look.
        if let kind = FilePreview.kind(for: item.name), !unpreviewablePaths.contains(item.path) {
            openPreview(item, kind: kind)
            return
        }

        // Anything the app can't preview: show its details instead.
        detailsItem = item
    }

    /// Downloads the file, then opens it in Quick Look.
    private func openPreview(_ item: SMBItem, kind: FilePreview.Kind) {
        cancelPreview()
        let download = FilePreviewDownload(item: item)
        previewDownload = download
        previewTask = Task {
            do {
                let url = try await download.run(kind: kind, store: smbStore)
                guard !Task.isCancelled, previewDownload === download else {
                    FilePreview.remove(url)
                    return
                }
                previewDownload = nil
                previewFile = PreviewFile(url: url, title: item.name)
            } catch {
                guard !Task.isCancelled, previewDownload === download else { return }
                previewDownload = nil
                if case FilePreviewDownload.Failure.notText = error {
                    unpreviewablePaths.insert(item.path)
                    detailsItem = item
                } else if !(error is CancellationError) {
                    previewError = "Couldn't open “\(item.name)”: \(error.localizedDescription)"
                }
            }
        }
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewDownload = nil
    }
}

/// A photo or video's thumbnail in the Files grid or list. Loads it while on
/// screen, and redraws only when its own thumbnail changes.
private struct MediaThumbnail: View {
    @EnvironmentObject private var smbStore: SMBStore

    let entry: ThumbnailEntry
    let item: SMBItem
    let isVideo: Bool
    let style: SMBDirectoryView.ThumbnailStyle

    var body: some View {
        content
            .onAppear { smbStore.thumbnails.didAppear(entry) }
            .onDisappear { smbStore.thumbnails.didDisappear(entry) }
            .task(id: entry.id) {
                await smbStore.thumbnails.load(item)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let image = entry.image {
            AspectFitThumbnail(
                image: image,
                maxWidth: style.containerWidth,
                maxHeight: style.containerHeight,
                showsPlayButton: isVideo,
                playButtonSize: style.playButtonSize
            )

        } else if entry.failed {
            placeholder

        } else {
            // Fills the box, so the spinner is in its middle rather than sitting
            // on the bottom with the grid's pictures.
            ZStack {
                ProgressView()

                if isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: style.playButtonSize))
                        .foregroundStyle(.white)
                        .shadow(radius: style == .grid ? 4 : 2)
                }
            }
            .frame(width: style.containerWidth, height: style.containerHeight)
        }
    }

    /// Stands in for a photo or video whose thumbnail couldn't be made.
    private var placeholder: some View {
        let width = style == .grid ? 88.0 : 36.0
        return RoundedRectangle(cornerRadius: style.cornerRadius / 1.5)
            .fill(Color(white: 0.18))
            .frame(width: width, height: width * 0.75)
            .overlay {
                Image(systemName: isVideo ? "film" : "photo")
                    .font(.system(size: width * 0.3))
                    .foregroundStyle(.secondary)
            }
    }
}

/// The whole photo, scaled to fit its box, with square corners so none of it
/// is cut off.
private struct AspectFitThumbnail: View {
    let image: UIImage
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let showsPlayButton: Bool
    let playButtonSize: CGFloat

    var body: some View {
        ZStack {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: maxWidth, maxHeight: maxHeight)

            if showsPlayButton {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: playButtonSize))
                    .foregroundStyle(.white)
                    .shadow(radius: playButtonSize > 20 ? 4 : 2)
            }
        }
    }
}

private struct ViewModeToolbarButton: View {
    @Binding var showGrid: Bool

    var body: some View {
        Button {
            showGrid.toggle()
        } label: {
            Image(systemName: showGrid ? "list.bullet" : "square.grid.2x2")
        }
        .accessibilityLabel(showGrid ? "Show list view" : "Show grid view")
    }
}

private struct FolderItemCountLabel: View {
    @EnvironmentObject private var smbStore: SMBStore
    let item: SMBItem

    private var label: String? {
        smbStore.folderItemCountLabel(for: item.path)
    }

    var body: some View {
        Text(label ?? "0 items")
            .font(.caption)
            .foregroundStyle(label == nil ? .clear : .secondary)
            .accessibilityLabel(label ?? "Loading item count")
    }
}

/// Starring or unstarring a folder from its long-press menu.
struct FavoriteMenuAction {
    let isFavorite: Bool
    let toggle: () -> Void
}

extension View {
    /// Long-press menu on a file or folder: Get Info, Add to Favorites
    /// (folders), Send To, and copying its name or path.
    func itemContextMenu(
        for item: SMBItem,
        showInfo: @escaping (SMBItem) -> Void,
        sendTo: ((SMBItem) -> Void)? = nil,
        favorite: FavoriteMenuAction? = nil
    ) -> some View {
        contextMenu {
            Button {
                showInfo(item)
            } label: {
                Label("Get Info", systemImage: "info.circle")
            }

            if let favorite {
                Button {
                    favorite.toggle()
                } label: {
                    Label(
                        favorite.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                        systemImage: favorite.isFavorite ? "star.slash" : "star"
                    )
                }
            }

            if let sendTo {
                Button {
                    sendTo(item)
                } label: {
                    Label("Copy To…", systemImage: "doc.on.doc")
                }
            }

            Divider()

            Button {
                UIPasteboard.general.string = item.name
            } label: {
                Label("Copy Name", systemImage: "doc.on.doc")
            }

            Button {
                UIPasteboard.general.string = item.path.hasPrefix("/") ? item.path : "/" + item.path
            } label: {
                Label("Copy Path", systemImage: "folder")
            }
        }
    }
}
