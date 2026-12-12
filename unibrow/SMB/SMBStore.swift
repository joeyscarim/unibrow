import Foundation
import AMSMB2
import UIKit
import Combine

@MainActor
final class SMBStore: ObservableObject {
    @Published var isConnected = false
    @Published var isLoading = false
    @Published var connectionSummary = ""
    @Published var currentPath = "/"
    @Published var items: [SMBItem] = []
    @Published private(set) var folderItemCounts: [String: Int] = [:]

    /// Photo and video thumbnails. Views observe each file's entry directly
    /// rather than this store, so thumbnails arriving don't redraw whole folders.
    let thumbnails = ThumbnailLoader()

    private var client: SMB2Manager?
    private(set) var activeConnectionID: UUID?
    private var activeThumbnailCacheNamespace = "" {
        didSet { thumbnails.namespace = activeThumbnailCacheNamespace }
    }

    private var loadingFolderCountPaths = Set<String>()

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
        thumbnails.ensureCacheDirectory()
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
        thumbnails.attach(
            client: newClient,
            serverURL: serverURL,
            credential: credential,
            share: cleanedShare,
            encrypted: connection.useEncryption
        )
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
        thumbnails.detach()
        folderItemCounts = [:]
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
        try await loadDirectory(path: item.path)
    }

    func goUp() async throws {
        guard currentPath != "/" else { return }

        let normalized = currentPath.hasSuffix("/") ? String(currentPath.dropLast()) : currentPath
        let parent = (normalized as NSString).deletingLastPathComponent
        let nextPath = parent.isEmpty ? "/" : parent

        try await loadDirectory(path: nextPath)
    }

    func loadFileData(path: String) async throws -> Data {
        guard let client else {
            throw SMBStoreError.notConnected
        }

        return try await client.contents(atPath: path)
    }

    /// Reads part of a file, e.g. a chunk to send elsewhere.
    func readFile(_ item: SMBItem, range: Range<Int64>) async throws -> Data {
        guard let client else {
            throw SMBStoreError.notConnected
        }
        return try await client.contents(atPath: item.path, range: range)
    }

    /// Feeds Apple's player the video straight off the share.
    func makeVideoResourceLoader(for item: SMBItem) throws -> SMBAssetResourceLoader {
        guard let client else {
            throw SMBStoreError.notConnected
        }
        let path = item.path
        return SMBAssetResourceLoader(fileName: item.name, fileSize: item.size ?? 0, configuration: .playback) { range in
            try await client.contents(atPath: path, range: range)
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
        MediaFileTypes.isImage(name)
    }

    /// Videos AVFoundation can read: Apple's player tries these first.
    func canPlayNatively(_ name: String) -> Bool {
        MediaFileTypes.avFoundationVideoExtensions.contains(MediaFileTypes.fileExtension(name))
    }

    func isVideoFile(_ name: String) -> Bool {
        MediaFileTypes.isVideo(name)
    }

    func clearThumbnailCache() async {
        await thumbnails.clearCache()
    }

    func thumbnailCacheSizeInBytes() async -> Int64 {
        let cacheURL = thumbnails.cacheDirectoryURL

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
}
