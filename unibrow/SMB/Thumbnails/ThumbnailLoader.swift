import AMSMB2
import Foundation
import UIKit

/// Makes, caches and hands out photo and video thumbnails for the connected share.
///
/// - Downloads run over their own small pool of SMB connections, because one
///   AMSMB2 connection only has one request in flight at a time. This also keeps
///   thumbnails from slowing down browsing and video playback, which use the
///   main connection.
/// - On-screen tiles go first. When a tile scrolls away its request is dropped,
///   including a download already under way.
/// - Tiles a little past the visible area are prefetched at low priority.
/// - Large JPEGs show their small embedded preview while the full file loads.
/// - Videos read only the bytes AVFoundation needs for one frame.
@MainActor
final class ThumbnailLoader {
    /// Extra SMB connections (and so parallel downloads) used for thumbnails.
    static let connectionCount = 3

    /// Enough to hold a JPEG's whole EXIF header (and its embedded preview).
    private static let previewByteCount: Int64 = 128 * 1024
    private static let imageMaxBytes: Int64 = 50 * 1024 * 1024

    /// Cache-key namespace for the connected share. Thumbnails from different
    /// shares never mix.
    var namespace = "" {
        didSet {
            if namespace != oldValue { resetEntries() }
        }
    }

    private var mainClient: SMB2Manager?
    /// Thumbnail connections by limiter slot. A slot without one (still
    /// connecting, or refused by the server) falls back to the main connection.
    private var poolClients: [Int: SMB2Manager] = [:]
    /// Bumped on every connect and disconnect so late results from the old
    /// connection are ignored.
    private var generation = 0

    private var entries: [String: ThumbnailEntry] = [:]
    private var loads: [String: Load] = [:]
    private var prefetchKeys: Set<String> = []
    private var limiter = ThumbnailLoadLimiter(slots: connectionCount)

    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    /// One thumbnail being made, shared by every tile (and prefetch) that wants it.
    private final class Load {
        let limiter: ThumbnailLoadLimiter
        var task: Task<Void, Never>?
        var visibleRequests = Set<UUID>()
        var wantedForPrefetch = false
        private(set) var isCancelled = false

        init(limiter: ThumbnailLoadLimiter) {
            self.limiter = limiter
        }

        var isWanted: Bool { !visibleRequests.isEmpty || wantedForPrefetch }

        func cancel() {
            isCancelled = true
            task?.cancel()
        }
    }

    // MARK: - Connection

    /// Starts using `client`, and opens the extra thumbnail connections in the background.
    func attach(
        client: SMB2Manager,
        serverURL: URL,
        credential: URLCredential,
        share: String,
        encrypted: Bool
    ) {
        detach()
        mainClient = client
        let currentGeneration = generation

        for slot in 0..<Self.connectionCount {
            Task { [weak self] in
                guard let extra = SMB2Manager(url: serverURL, credential: credential) else { return }
                do {
                    try await extra.connectShare(name: share, encrypted: encrypted)
                } catch {
                    return
                }

                guard let self, self.generation == currentGeneration else {
                    try? await extra.disconnectShare(gracefully: false)
                    return
                }
                self.poolClients[slot] = extra
            }
        }
    }

    func detach() {
        generation += 1
        cancelAllLoads()
        resetEntries()

        let pool = Array(poolClients.values)
        poolClients.removeAll()
        mainClient = nil
        limiter = ThumbnailLoadLimiter(slots: Self.connectionCount)

        if !pool.isEmpty {
            Task.detached {
                for client in pool {
                    try? await client.disconnectShare(gracefully: false)
                }
            }
        }
    }

    // MARK: - What views use

    /// The thumbnail state for a photo or video. Views read `image`, `isPreview`
    /// and `failed` from it, and only redraw when this entry changes.
    func entry(for item: SMBItem) -> ThumbnailEntry {
        let key = cacheKey(for: item)
        if let entry = entries[key] {
            return entry
        }
        let entry = ThumbnailEntry(key: key, memoryCache: memoryCache)
        entries[key] = entry
        return entry
    }

    /// Call when a tile showing `entry` appears. Keeps its image in memory while shown.
    func didAppear(_ entry: ThumbnailEntry) {
        entry.viewerCount += 1
        if entry.storedImage == nil, let cached = entry.image {
            entry.storedImage = cached
        }
    }

    /// Call when a tile showing `entry` disappears. Once no tile shows it, the full
    /// image is only kept in the memory cache, which can drop it under pressure.
    func didDisappear(_ entry: ThumbnailEntry) {
        entry.viewerCount = max(0, entry.viewerCount - 1)
        if entry.viewerCount == 0, !entry.isPreview {
            entry.storedImage = nil
        }
    }

    /// Loads the thumbnail for an on-screen tile. Run it from the tile's `.task`:
    /// when the tile goes away the task is cancelled and, if nothing else wants
    /// this thumbnail, so is its download.
    func load(_ item: SMBItem) async {
        guard canHaveThumbnail(item) else { return }

        let entry = entry(for: item)
        if entry.isComplete {
            if entry.storedImage == nil, entry.viewerCount > 0 {
                entry.storedImage = entry.image
            }
            return
        }

        guard mainClient != nil else { return }

        let key = entry.key
        let load = activeLoad(for: key) ?? startLoad(item, entry: entry)
        let token = UUID()
        if load.visibleRequests.isEmpty {
            let limiter = load.limiter
            Task { await limiter.promote(key) }
        }
        load.visibleRequests.insert(token)

        await withTaskCancellationHandler {
            await load.task?.value
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.endVisibleRequest(token, key: key)
            }
        }

        endVisibleRequest(token, key: key)
    }

    /// Starts low-priority loads for the media around `index` (normally the tile
    /// that just appeared), and drops prefetches that are now out of range.
    func prefetch(around index: Int, in items: [SMBItem], ahead: Int, behind: Int) {
        guard mainClient != nil, items.indices.contains(index) else { return }

        let lower = max(0, index - behind)
        let upper = min(items.count - 1, index + ahead)
        var wanted = Set<String>()

        for item in items[lower...upper] where canHaveThumbnail(item) {
            let entry = entry(for: item)
            guard !entry.isComplete else { continue }

            wanted.insert(entry.key)
            let load = activeLoad(for: entry.key) ?? startLoad(item, entry: entry)
            load.wantedForPrefetch = true
        }

        for key in prefetchKeys.subtracting(wanted) {
            guard let load = loads[key] else { continue }
            load.wantedForPrefetch = false
            if !load.isWanted { load.cancel() }
        }

        prefetchKeys = wanted
    }

    // MARK: - Disk cache

    var cacheDirectoryURL: URL {
        URL.cachesDirectory.appendingPathComponent(
            ProtectedFileStorage.thumbnailCacheDirectoryName,
            isDirectory: true
        )
    }

    func ensureCacheDirectory() {
        try? ProtectedFileStorage.ensureThumbnailCacheDirectory(at: cacheDirectoryURL)
    }

    func clearCache() async {
        cancelAllLoads()
        resetEntries()
        memoryCache.removeAllObjects()

        let cacheURL = cacheDirectoryURL
        await Task.detached(priority: .utility) {
            if FileManager.default.fileExists(atPath: cacheURL.path) {
                try? FileManager.default.removeItem(at: cacheURL)
            }
            try? ProtectedFileStorage.ensureThumbnailCacheDirectory(at: cacheURL)
            ThumbnailCacheEncryption.deleteEncryptionKey()
        }.value
    }

    // MARK: - Loading

    private func canHaveThumbnail(_ item: SMBItem) -> Bool {
        !item.isDirectory && (MediaFileTypes.isImage(item.name) || MediaFileTypes.isVideo(item.name))
    }

    /// The load under way for `key`, unless it was cancelled and is just winding down.
    private func activeLoad(for key: String) -> Load? {
        guard let load = loads[key], !load.isCancelled else { return nil }
        return load
    }

    private func startLoad(_ item: SMBItem, entry: ThumbnailEntry) -> Load {
        let load = Load(limiter: limiter)
        let key = entry.key
        loads[key] = load

        load.task = Task { [weak self] in
            await self?.performLoad(item, entry: entry, load: load)
            guard let self else { return }
            if self.loads[key] === load {
                self.loads[key] = nil
            }
        }
        return load
    }

    private func endVisibleRequest(_ token: UUID, key: String) {
        guard let load = loads[key], load.visibleRequests.remove(token) != nil else { return }
        if !load.isWanted {
            load.cancel()
        }
    }

    private func cancelAllLoads() {
        for load in loads.values {
            load.cancel()
        }
        loads.removeAll()
        prefetchKeys.removeAll()
    }

    /// Forgets every entry. Tiles key their load task on the entry's id, so they
    /// pick up fresh entries and load again.
    private func resetEntries() {
        entries.removeAll()
    }

    private func performLoad(_ item: SMBItem, entry: ThumbnailEntry, load: Load) async {
        let cacheURL = cacheURL(for: entry.key)
        let startGeneration = generation

        if let diskImage = await ThumbnailRenderer.readFromDisk(at: cacheURL) {
            finish(entry, with: diskImage)
            return
        }

        let priority: ThumbnailLoadLimiter.Priority = load.visibleRequests.isEmpty ? .prefetch : .visible
        guard let slot = await load.limiter.acquire(key: entry.key, priority: priority) else { return }

        if !Task.isCancelled, generation == startGeneration {
            ensureCacheDirectory()
            await generate(item, entry: entry, slot: slot, cacheURL: cacheURL)
        }

        await load.limiter.release(slot)
    }

    private func generate(_ item: SMBItem, entry: ThumbnailEntry, slot: Int, cacheURL: URL) async {
        let startGeneration = generation
        var client = poolClients[slot] ?? mainClient

        // Retry once on the main connection if a thumbnail connection failed
        // (the server may have dropped an idle session).
        for attempt in 0..<2 {
            guard let currentClient = client else { return }

            do {
                let image = MediaFileTypes.isImage(item.name)
                    ? try await makePhotoThumbnail(item, entry: entry, client: currentClient, cacheURL: cacheURL)
                    : try await makeVideoThumbnail(item, client: currentClient, cacheURL: cacheURL)

                guard generation == startGeneration else { return }
                finish(entry, with: image)
                return
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), generation == startGeneration else {
                    return
                }

                if attempt == 0, currentClient !== mainClient, error.isConnectionFailure {
                    if poolClients[slot] === currentClient {
                        poolClients[slot] = nil
                    }
                    client = mainClient
                    continue
                }

                entry.failed = true
                return
            }
        }
    }

    private func makePhotoThumbnail(
        _ item: SMBItem,
        entry: ThumbnailEntry,
        client: SMB2Manager,
        cacheURL: URL
    ) async throws -> UIImage {
        let size = item.size ?? 0
        guard size <= Self.imageMaxBytes else {
            throw SMBStoreError.thumbnailGenerationFailed
        }

        var data: Data
        let ext = MediaFileTypes.fileExtension(item.name)

        if size > Self.previewByteCount,
           MediaFileTypes.embeddedPreviewExtensions.contains(ext),
           entry.image == nil {
            // Grab the header first and show its embedded preview right away, then
            // fetch the rest (without re-reading the header) for the sharp version.
            data = try await Self.download(client: client, path: item.path, range: 0..<Self.previewByteCount)

            if let preview = await ThumbnailRenderer.embeddedPreview(from: data),
               entry.image == nil,
               !Task.isCancelled {
                entry.storedImage = preview
                entry.isPreview = true
            }

            let rest = try await Self.download(client: client, path: item.path, range: Int64(data.count)..<size)
            data.append(rest)
        } else if size > 0 {
            data = try await Self.download(client: client, path: item.path, range: 0..<size)
        } else {
            // Size unknown: read up to the limit.
            data = try await Self.download(client: client, path: item.path, range: 0..<Self.imageMaxBytes)
        }

        // Decoding a partial JPEG "succeeds" with the missing rows left gray.
        if size > 0, Int64(data.count) != size {
            throw SMBStoreError.thumbnailGenerationFailed
        }

        guard let image = await ThumbnailRenderer.makeImageThumbnail(from: data, cacheURL: cacheURL) else {
            throw SMBStoreError.thumbnailGenerationFailed
        }
        return image
    }

    private func makeVideoThumbnail(_ item: SMBItem, client: SMB2Manager, cacheURL: URL) async throws -> UIImage {
        var size = item.size ?? 0
        if size <= 0 {
            let attributes = try await client.attributesOfItem(atPath: item.path)
            size = (attributes[.fileSizeKey] as? Int64) ?? 0
        }
        guard size > 0 else {
            throw SMBStoreError.thumbnailGenerationFailed
        }

        // AVFoundation is the quicker path for the formats it reads; VLC handles
        // the rest (WebM, MKV, AVI, …) and anything AVFoundation chokes on.
        if MediaFileTypes.avFoundationVideoExtensions.contains(MediaFileTypes.fileExtension(item.name)) {
            do {
                return try await ThumbnailRenderer.makeVideoThumbnail(
                    client: client,
                    path: item.path,
                    fileSize: size,
                    cacheURL: cacheURL
                )
            } catch {
                try Task.checkCancellation()
                if error.isConnectionFailure { throw error }
            }
        }

        let frame = try await VLCFrameGrabber.frame(
            client: client,
            path: item.path,
            fileSize: size,
            maxPixelSize: ThumbnailRenderer.maxPixelSize
        )
        return await ThumbnailRenderer.cacheVideoFrame(frame, at: cacheURL)
    }

    private func finish(_ entry: ThumbnailEntry, with image: UIImage) {
        memoryCache.setObject(image, forKey: entry.key as NSString, cost: Self.memoryCost(of: image))
        entry.failed = false
        entry.isPreview = false
        // Only hold it on the entry while a tile shows it; prefetched images wait
        // in the memory cache.
        entry.storedImage = entry.viewerCount > 0 ? image : nil
    }

    /// Reads a byte range, stopping early (and throwing) if the task is cancelled.
    private static func download(client: SMB2Manager, path: String, range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }

        let flag = CancellationFlag()
        let data = try await withTaskCancellationHandler {
            try await client.contents(atPath: path, range: range, progress: { _, _ in
                !flag.isCancelled
            })
        } onCancel: {
            flag.cancel()
        }

        // An aborted read returns what it had so far, so don't trust it.
        try Task.checkCancellation()
        return data
    }

    private static func memoryCost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(image.size.width * image.scale * image.size.height * image.scale * 4)
    }

    // MARK: - Keys

    private func cacheKey(for item: SMBItem) -> String {
        // Bump to regenerate cached thumbnails: "480" is the current size (was 200),
        // and "b" marks image thumbnails made from the whole file with transparency kept.
        let version = MediaFileTypes.isImage(item.name) ? "|480b" : "|480"
        let raw = "\(namespace)|\(item.path.lowercased())|\(item.size ?? 0)\(version)"
        return Data(raw.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
    }

    private func cacheURL(for key: String) -> URL {
        cacheDirectoryURL
            .appendingPathComponent(key)
            .appendingPathExtension("thumb")
    }
}

/// A flag a non-async callback (AMSMB2's progress handler) can check to see if
/// the task that started the read was cancelled.
private nonisolated final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
}

private extension Error {
    /// True for errors that mean the connection itself is gone, rather than
    /// something wrong with this one file.
    var isConnectionFailure: Bool {
        guard let posix = self as? POSIXError else { return false }
        switch posix.code {
        case .ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ETIMEDOUT, .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH, .EIO:
            return true
        default:
            return false
        }
    }
}
