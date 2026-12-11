import Foundation
import AMSMB2
import UIKit
import Combine
import AVFoundation
import ImageIO

@MainActor
final class SMBStore: ObservableObject {
    @Published var isConnected = false
    @Published var isLoading = false
    @Published var connectionSummary = ""
    @Published var currentPath = "/"
    @Published var items: [SMBItem] = []
    @Published var thumbnails: [String: UIImage] = [:]
    @Published private(set) var folderItemCounts: [String: Int] = [:]
    @Published private(set) var failedThumbnailKeys: Set<String> = []

    private var client: SMB2Manager?
    private(set) var activeConnectionID: UUID?
    private var activeThumbnailCacheNamespace = ""

    private let thumbnailMemoryCache = NSCache<NSString, UIImage>()
    private var loadingThumbnailPaths = Set<String>()
    private var loadingFolderCountPaths = Set<String>()
    private let thumbnailLimiter = ThumbnailLoadLimiter()

    /// Longest side of a cached thumbnail, in pixels. Big enough to stay sharp in the
    /// 3-across gallery on a 3x screen (tiles are ~400px and center-cropped).
    /// Changing this should also change the version in `thumbnailCacheKey`.
    private static let thumbnailMaxPixelSize = 480
    private static let imageFullReadMaxBytes: Int64 = 50 * 1024 * 1024


    private static let videoThumbnailChunkSizes: [Int64] = [
        5 * 1024 * 1024,
        15 * 1024 * 1024,
        50 * 1024 * 1024
    ]

    private static let hideHiddenFilesKey = "hideHiddenFiles"

    var hideHiddenFiles: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.hideHiddenFilesKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.hideHiddenFilesKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.hideHiddenFilesKey)
            folderItemCounts = [:]
            objectWillChange.send()
        }
    }

    init() {
        ProtectedFileStorage.sweepStaleTempVideos()
    }

    func connect(using savedConnection: SavedConnection) async throws {
        if isActiveConnection(savedConnection) {
            return
        }

        let cleanedHost = savedConnection.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedShare = savedConnection.share.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUsername = savedConnection.username.trimmingCharacters(in: .whitespacesAndNewlines)

        let keychainAccount = "\(cleanedHost)|\(cleanedShare)|\(cleanedUsername)"
        let resolvedPassword = KeychainService.loadPassword(account: keychainAccount)

        let connection = SMBConnection(
            host: cleanedHost,
            share: cleanedShare,
            username: cleanedUsername,
            password: resolvedPassword,
            useEncryption: savedConnection.useEncryption
        )

        try await connect(connection)
        activeConnectionID = savedConnection.id
        activeThumbnailCacheNamespace = savedConnection.id.uuidString
        ensureThumbnailCacheDirectory()
    }

    func isActiveConnection(_ connection: SavedConnection) -> Bool {
        isConnected && activeConnectionID == connection.id
    }

    func connect(_ connection: SMBConnection) async throws {
        let cleanedHost = connection.host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "smb://", with: "")

        guard !cleanedHost.isEmpty,
              let serverURL = URL(string: "smb://\(cleanedHost)") else {
            throw SMBStoreError.invalidServerURL
        }

        let cleanedShare = connection.share
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanedShare.isEmpty else {
            throw SMBStoreError.emptyShare
        }

        let cleanedUsername = connection.username
            .trimmingCharacters(in: .whitespacesAndNewlines)

        await disconnect()

        let credential = URLCredential(
            user: cleanedUsername,
            password: connection.password,
            persistence: .forSession
        )

        guard let newClient = SMB2Manager(url: serverURL, credential: credential) else {
            throw SMBStoreError.couldNotCreateClient
        }

        isLoading = true
        defer { isLoading = false }

        try await newClient.connectShare(name: cleanedShare, encrypted: connection.useEncryption)

        client = newClient
        isConnected = true
        currentPath = "/"
        connectionSummary = "\(cleanedHost)/\(cleanedShare)"

        if activeThumbnailCacheNamespace.isEmpty {
            activeThumbnailCacheNamespace = "\(cleanedHost.lowercased())|\(cleanedShare.lowercased())"
        }
    }

    func disconnect() async {
        let clientToDisconnect = client
        client = nil
        isConnected = false
        activeConnectionID = nil
        activeThumbnailCacheNamespace = ""
        currentPath = "/"
        connectionSummary = ""
        items = []
        thumbnails = [:]
        failedThumbnailKeys = []
        folderItemCounts = [:]
        loadingThumbnailPaths.removeAll()
        loadingFolderCountPaths.removeAll()

        if let clientToDisconnect {
            do {
                try await clientToDisconnect.disconnectShare(gracefully: true)
            } catch {
            }
        }
    }

    func loadDirectory(path: String) async throws {
        let mapped = try await directoryItems(at: path)
        items = mapped
        currentPath = path
    }

    func directoryItems(at path: String) async throws -> [SMBItem] {
        guard let client else {
            throw SMBStoreError.notConnected
        }

        let results = try await client.contentsOfDirectory(atPath: path)
        return Self.mapDirectoryResults(results, hideHiddenFiles: hideHiddenFiles)
    }

    func folderItemCountLabel(for path: String) -> String? {
        guard let count = folderItemCounts[path] else { return nil }
        return count == 1 ? "1 item" : "\(count) items"
    }

    func loadFolderItemCount(for item: SMBItem) async {
        guard item.isDirectory else { return }
        guard folderItemCounts[item.path] == nil else { return }
        guard !loadingFolderCountPaths.contains(item.path) else { return }
        guard client != nil else { return }

        loadingFolderCountPaths.insert(item.path)
        defer { loadingFolderCountPaths.remove(item.path) }

        do {
            let items = try await directoryItems(at: item.path)
            folderItemCounts[item.path] = items.count
        } catch {
        }
    }

    func loadFolderItemCounts(for items: [SMBItem]) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items where item.isDirectory {
                group.addTask {
                    await self.loadFolderItemCount(for: item)
                }
            }
        }
    }

    private static func mapDirectoryResults(
        _ results: [[URLResourceKey: Any]],
        hideHiddenFiles: Bool
    ) -> [SMBItem] {
        results.compactMap { entry in
            guard let name = entry[.nameKey] as? String,
                  let entryPath = entry[.pathKey] as? String,
                  let resourceType = entry[.fileResourceTypeKey] as? URLFileResourceType
            else {
                return nil
            }

            if name == "." || name == ".." {
                return nil
            }

            if hideHiddenFiles {
                if name.hasPrefix(".") {
                    return nil
                }

                if let isHidden = entry[.isHiddenKey] as? Bool, isHidden {
                    return nil
                }
            }

            return SMBItem(
                id: entryPath,
                name: name,
                path: entryPath,
                isDirectory: resourceType == .directory,
                size: entry[.fileSizeKey] as? Int64,
                modificationDate: entry[.contentModificationDateKey] as? Date,
                creationDate: entry[.creationDateKey] as? Date
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    func open(_ item: SMBItem) async throws {
        guard item.isDirectory else { return }
        thumbnails = [:]
        try await loadDirectory(path: item.path)
    }

    func goUp() async throws {
        guard currentPath != "/" else { return }

        let normalized = currentPath.hasSuffix("/") ? String(currentPath.dropLast()) : currentPath
        let parent = (normalized as NSString).deletingLastPathComponent
        let nextPath = parent.isEmpty ? "/" : parent

        thumbnails = [:]
        try await loadDirectory(path: nextPath)
    }

    func loadFileData(path: String) async throws -> Data {
        guard let client else {
            throw SMBStoreError.notConnected
        }

        return try await client.contents(atPath: path)
    }

    func loadThumbnail(for item: SMBItem) async {
        let cacheKey = thumbnailCacheKey(for: item)
        guard thumbnails[cacheKey] == nil, !failedThumbnailKeys.contains(cacheKey) else { return }
        guard !loadingThumbnailPaths.contains(item.path) else { return }
        guard client != nil else { return }

        loadingThumbnailPaths.insert(item.path)
        defer { loadingThumbnailPaths.remove(item.path) }

        let memoryKey = cacheKey as NSString

        if let cachedImage = thumbnailMemoryCache.object(forKey: memoryKey) {
            thumbnails[cacheKey] = cachedImage
            return
        }

        let cacheURL = thumbnailCacheURL(for: item)

        if let diskImage = await Self.loadThumbnailFromDisk(at: cacheURL) {
            thumbnailMemoryCache.setObject(diskImage, forKey: memoryKey)
            thumbnails[cacheKey] = diskImage
            return
        }

        await thumbnailLimiter.acquire()
        defer {
            Task { await thumbnailLimiter.release() }
        }

        guard client != nil else { return }

        ensureThumbnailCacheDirectory()

        if isImageFile(item.name) {
            do {
                let image = try await loadImageThumbnail(for: item, cacheURL: cacheURL)
                guard client != nil else { return }
                thumbnailMemoryCache.setObject(image, forKey: memoryKey)
                thumbnails[cacheKey] = image
            } catch {
                if client != nil { failedThumbnailKeys.insert(cacheKey) }
            }
            return
        }

        if isVideoFile(item.name) {
            let ext = (item.name as NSString).pathExtension.lowercased()
            guard Self.nativeThumbnailVideoExtensions.contains(ext) else {
                failedThumbnailKeys.insert(cacheKey)
                return
            }

            do {
                let image = try await loadVideoThumbnail(for: item, cacheURL: cacheURL)
                guard client != nil else { return }
                thumbnailMemoryCache.setObject(image, forKey: memoryKey)
                thumbnails[cacheKey] = image
            } catch {
                if client != nil { failedThumbnailKeys.insert(cacheKey) }
            }

            return
        }
    }

    /// A stream that reads the video straight off the share for VLC to play.
    func makeVideoStream(for item: SMBItem) throws -> SMBFileInputStream {
        guard let client else {
            throw SMBStoreError.notConnected
        }
        return SMBFileInputStream(client: client, path: item.path, fileSize: item.size ?? 0)
    }

    func isImageFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".png")
            || lower.hasSuffix(".jpg")
            || lower.hasSuffix(".jpeg")
            || lower.hasSuffix(".gif")
            || lower.hasSuffix(".webp")
    }

    /// Videos VLC can play.
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv",
        "ts", "m2ts", "mts", "mpg", "mpeg", "3gp", "ogv"
    ]

    /// Videos AVFoundation can read, so we can make a thumbnail for them.
    private static let nativeThumbnailVideoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    func isVideoFile(_ name: String) -> Bool {
        Self.videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// True once a thumbnail can't be made, so the UI can stop showing a spinner.
    func thumbnailFailed(for item: SMBItem) -> Bool {
        failedThumbnailKeys.contains(thumbnailCacheKey(for: item))
    }

    func thumbnail(for item: SMBItem) -> UIImage? {
        thumbnails[thumbnailCacheKey(for: item)]
    }

    private var thumbnailCacheDirectoryURL: URL {
        URL.cachesDirectory.appendingPathComponent(
            ProtectedFileStorage.thumbnailCacheDirectoryName,
            isDirectory: true
        )
    }

    private func ensureThumbnailCacheDirectory() {
        try? ProtectedFileStorage.ensureThumbnailCacheDirectory(at: thumbnailCacheDirectoryURL)
    }

    func clearThumbnailCache() async {
        thumbnails = [:]
        loadingThumbnailPaths.removeAll()
        thumbnailMemoryCache.removeAllObjects()

        let cacheURL = thumbnailCacheDirectoryURL

        await Task.detached(priority: .utility) {
            if FileManager.default.fileExists(atPath: cacheURL.path) {
                try? FileManager.default.removeItem(at: cacheURL)
            }
            try? ProtectedFileStorage.ensureThumbnailCacheDirectory(at: cacheURL)
        }.value

        ThumbnailCacheEncryption.deleteEncryptionKey()
    }

    func thumbnailCacheSizeInBytes() async -> Int64 {
        let cacheURL = thumbnailCacheDirectoryURL

        return await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: cacheURL.path),
                  let enumerator = FileManager.default.enumerator(
                    at: cacheURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                  )
            else {
                return Int64(0)
            }

            var totalSize: Int64 = 0

            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                      values.isDirectory != true
                else {
                    continue
                }

                totalSize += Int64(values.fileSize ?? 0)
            }

            return totalSize
        }.value
    }

    func formattedThumbnailCacheSize() async -> String {
        let bytes = await thumbnailCacheSizeInBytes()
        return ByteCountFormatter.string(
            fromByteCount: bytes,
            countStyle: .file
        )
    }

    private func partialFileData(for item: SMBItem, maxBytes: Int64) async throws -> Data {
        guard let client else {
            throw SMBStoreError.notConnected
        }

        let fileSize = item.size ?? 0
        let byteCount: UInt64

        if fileSize > 0 {
            byteCount = UInt64(min(maxBytes, fileSize))
        } else {
            byteCount = UInt64(maxBytes)
        }

        guard byteCount > 0 else {
            return Data()
        }

        return try await client.contents(atPath: item.path, range: 0..<byteCount)
    }

    /// Thumbnails are made from the whole file. Decoding only the first part of a
    /// JPEG "succeeds" with the missing rows left gray, so partial reads aren't used.
    private func loadImageThumbnail(for item: SMBItem, cacheURL: URL) async throws -> UIImage {
        try await loadFullFileImageThumbnail(for: item, cacheURL: cacheURL)
    }

    private func loadFullFileImageThumbnail(for item: SMBItem, cacheURL: URL) async throws -> UIImage {
        let data = try await fullFileImageData(for: item)

        if Self.isPNGFile(item.name), !Self.isCompletePNG(data) {
            throw SMBStoreError.thumbnailGenerationFailed
        }

        guard let image = await Self.downsampleAndCacheImageThumbnail(from: data, cacheURL: cacheURL) else {
            throw SMBStoreError.thumbnailGenerationFailed
        }

        return image
    }

    private func fullFileImageData(for item: SMBItem) async throws -> Data {
        if let fileSize = item.size, fileSize > 0 {
            guard fileSize <= Self.imageFullReadMaxBytes else {
                throw SMBStoreError.thumbnailGenerationFailed
            }

            return try await loadFileData(path: item.path)
        }

        return try await partialFileData(for: item, maxBytes: Self.imageFullReadMaxBytes)
    }

    private static func isPNGFile(_ name: String) -> Bool {
        name.lowercased().hasSuffix(".png")
    }

    private nonisolated static func isCompletePNG(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }

        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        guard data.prefix(8) == pngSignature else { return true }

        let iendTrailer = Data([0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
        return data.suffix(12) == iendTrailer
    }

    private func loadVideoThumbnail(for item: SMBItem, cacheURL: URL) async throws -> UIImage {
        let fileExtension = (item.name as NSString).pathExtension
        var lastError: Error?

        for chunkSize in Self.videoThumbnailChunkSizes {
            guard client != nil else {
                throw SMBStoreError.notConnected
            }

            do {
                let data = try await partialFileData(for: item, maxBytes: chunkSize)
                let image = try await Self.generateVideoThumbnail(
                    from: data,
                    fileExtension: fileExtension,
                    cacheURL: cacheURL
                )
                return image
            } catch {
                lastError = error

                if let fileSize = item.size, fileSize > 0, chunkSize >= fileSize {
                    break
                }
            }
        }

        throw lastError ?? SMBStoreError.thumbnailGenerationFailed
    }

    private static func loadThumbnailFromDisk(at url: URL) async -> UIImage? {
        await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }

            if let decrypted = try? ProtectedFileStorage.readEncryptedThumbnail(from: url),
               let image = UIImage(data: decrypted) {
                return image
            }

            // Legacy unencrypted JPEG cache entries.
            return UIImage(contentsOfFile: url.path)
        }.value
    }

    private static func downsampleAndCacheImageThumbnail(from data: Data, cacheURL: URL) async -> UIImage? {
        await Task.detached(priority: .utility) {
            if data.count >= 8 {
                let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
                if data.prefix(8) == pngSignature, !isCompletePNG(data) {
                    return nil
                }
            }

            let sourceOptions = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ] as CFDictionary

            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
                  CGImageSourceGetCount(source) > 0
            else {
                return nil
            }

            let thumbnailOptions = [
                // Always render from the full image: the preview many photos embed
                // is ~160px, too small for the gallery.
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixelSize
            ] as CFDictionary

            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
                return nil
            }

            let image = UIImage(cgImage: cgImage)

            // Keep transparency (e.g. the shadow around macOS window screenshots):
            // JPEG has no alpha channel and would flatten it to a solid color.
            let encoded = hasAlpha(cgImage)
                ? image.pngData()
                : image.jpegData(compressionQuality: 0.8)
            if let encoded {
                try? ProtectedFileStorage.writeEncryptedThumbnail(encoded, to: cacheURL)
            }

            return image
        }.value
    }

    private nonisolated static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            true
        default:
            false
        }
    }

    private static func generateVideoThumbnail(
        from data: Data,
        fileExtension: String,
        cacheURL: URL
    ) async throws -> UIImage {
        try await Task.detached(priority: .utility) {
            let tempURL = ProtectedFileStorage.makeTempVideoURL(fileExtension: fileExtension)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            try ProtectedFileStorage.writeProtectedData(data, to: tempURL)

            let asset = AVURLAsset(url: tempURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: thumbnailMaxPixelSize, height: thumbnailMaxPixelSize)

            let result = try await generator.image(
                at: CMTime(seconds: 1, preferredTimescale: 600)
            )

            let image = UIImage(cgImage: result.image)

            if let jpegData = image.jpegData(compressionQuality: 0.8) {
                try? ProtectedFileStorage.writeEncryptedThumbnail(jpegData, to: cacheURL)
            }

            return image
        }.value
    }

    private func thumbnailCacheKey(for item: SMBItem) -> String {
        let namespace = activeThumbnailCacheNamespace.isEmpty
            ? connectionSummary.lowercased()
            : activeThumbnailCacheNamespace
        // Bump to regenerate cached thumbnails: "480" is the current size (was 200),
        // and "b" marks image thumbnails made from the whole file with transparency kept.
        let version = isImageFile(item.name) ? "|480b" : "|480"
        let raw = "\(namespace)|\(item.path.lowercased())|\(item.size ?? 0)\(version)"
        return Data(raw.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-"
            )
    }

    private func thumbnailCacheURL(for item: SMBItem) -> URL {
        thumbnailCacheDirectoryURL
            .appendingPathComponent(thumbnailCacheKey(for: item))
            .appendingPathExtension("thumb")
    }
}
