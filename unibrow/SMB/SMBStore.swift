import Foundation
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

    /// The connected server. Everything Files does goes through this, so it
    /// works the same over SMB, SFTP, or in a Files app folder.
    private var fileSystem: (any RemoteFileSystem)?
    /// Which place is open: a share's ID, an SFTP place's (see `FilesPlace`), or
    /// a Files app folder's.
    private(set) var activePlaceID: String?
    /// Where the open place starts: "/" for a share, a folder such as
    /// "/home/joey" over SFTP.
    private(set) var rootPath = "/"
    /// The SSH connection behind an SFTP place, closed on disconnect.
    private var sftpSession: SFTPSession?
    private var activeThumbnailCacheNamespace = "" {
        didSet { thumbnails.namespace = activeThumbnailCacheNamespace }
    }

    private var loadingFolderCountPaths = Set<String>()

    static let hideHiddenFilesKey = "hideHiddenFiles"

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

    /// The order folders are listed in, in the list and the gallery alike.
    var sortOrder: FileSortOrder {
        get {
            UserDefaults.standard.string(forKey: FileSortOrder.storageKey)
                .flatMap(FileSortOrder.init(rawValue:)) ?? .name
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: FileSortOrder.storageKey)
            objectWillChange.send()
        }
    }

    init() {
        ProtectedFileStorage.sweepStaleTempVideos()
        ProtectedFileStorage.removeLegacyThumbnailCache()
    }

    func connect(using savedConnection: SavedConnection, password: String) async throws {
        if isActive(placeID: savedConnection.id.uuidString) {
            return
        }

        // With several addresses, the first that answers.
        let hosts = savedConnection.candidateHosts
        let cleanedHost = await ReachableAddress.pick(from: hosts, port: MachineStatusStore.smbPort)
        let cleanedShare = savedConnection.share.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUsername = savedConnection.username.trimmingCharacters(in: .whitespacesAndNewlines)

        let connection = SMBConnection(
            host: cleanedHost,
            share: cleanedShare,
            username: cleanedUsername,
            password: password,
            useEncryption: savedConnection.useEncryption
        )

        do {
            try await connect(connection)
        } catch {
            ReachableAddress.forget(hosts, port: MachineStatusStore.smbPort)
            throw error
        }
        activePlaceID = savedConnection.id.uuidString
        activeThumbnailCacheNamespace = savedConnection.id.uuidString
        thumbnails.ensureCacheDirectory()
    }

    func isActive(placeID: String) -> Bool {
        isConnected && activePlaceID == placeID
    }

    /// Browses over SFTP using a session that has already connected. The store
    /// owns the session from here and closes it on disconnect.
    func attach(sftpSession session: SFTPSession, placeID: String, rootPath: String) async throws {
        await disconnect()
        guard let newFileSystem = session.fileSystem else {
            session.disconnect()
            throw SMBStoreError.notConnected
        }

        sftpSession = session
        fileSystem = newFileSystem
        thumbnails.attach(fileSystem: newFileSystem)
        isConnected = true
        self.rootPath = rootPath
        currentPath = rootPath
        // The address it connected at, which matters with several.
        var connected = session.connection
        connected.host = session.host ?? connected.host
        connectionSummary = connected.displayAddress
        activePlaceID = placeID
        activeThumbnailCacheNamespace = placeID
        thumbnails.ensureCacheDirectory()
    }

    /// Browses a folder picked from the Files app. The store closes it on
    /// disconnect.
    func attach(localFileSystem newFileSystem: LocalFileSystem, placeID: String, summary: String) async {
        await disconnect()

        fileSystem = newFileSystem
        thumbnails.attach(fileSystem: newFileSystem)
        isConnected = true
        rootPath = "/"
        currentPath = "/"
        connectionSummary = summary
        activePlaceID = placeID
        activeThumbnailCacheNamespace = placeID
        thumbnails.ensureCacheDirectory()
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

        isLoading = true
        defer { isLoading = false }

        let newFileSystem = try await SMBFileSystem.connect(
            serverURL: serverURL,
            credential: credential,
            share: cleanedShare,
            encrypted: connection.useEncryption
        )

        fileSystem = newFileSystem
        thumbnails.attach(fileSystem: newFileSystem)
        isConnected = true
        rootPath = "/"
        currentPath = "/"
        connectionSummary = "\(cleanedHost)/\(cleanedShare)"

        if activeThumbnailCacheNamespace.isEmpty {
            activeThumbnailCacheNamespace = "\(cleanedHost.lowercased())|\(cleanedShare.lowercased())"
        }
    }

    func disconnect() async {
        let fileSystemToClose = fileSystem
        fileSystem = nil
        let sessionToClose = sftpSession
        sftpSession = nil
        isConnected = false
        activePlaceID = nil
        activeThumbnailCacheNamespace = ""
        rootPath = "/"
        currentPath = "/"
        connectionSummary = ""
        items = []
        thumbnails.detach()
        folderItemCounts = [:]
        loadingFolderCountPaths.removeAll()

        await fileSystemToClose?.close()
        sessionToClose?.disconnect()
    }

    func loadDirectory(path: String) async throws {
        let mapped = try await directoryItems(at: path)
        items = mapped
        currentPath = path
    }

    func directoryItems(at path: String) async throws -> [SMBItem] {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }

        let entries = try await fileSystem.contentsOfDirectory(at: path)
        return sortOrder.sorted(Self.items(from: entries, hideHiddenFiles: hideHiddenFiles))
    }

    /// Makes a folder called `name` inside `folder`, and returns its path.
    @discardableResult
    func createFolder(named name: String, in folder: String) async throws -> String {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }
        let path = Self.join(folder, name)
        try await fileSystem.createDirectory(at: path)
        folderItemCounts[folder] = nil
        return path
    }

    /// `name` inside `folder`, keeping the folder's style ("/a" or "a").
    static func join(_ folder: String, _ name: String) -> String {
        if folder.isEmpty { return name }
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    func folderItemCountLabel(for path: String) -> String? {
        guard let count = folderItemCounts[path] else { return nil }
        return count == 1 ? "1 item" : "\(count) items"
    }

    func loadFolderItemCount(for item: SMBItem) async {
        guard item.isDirectory else { return }
        guard folderItemCounts[item.path] == nil else { return }
        guard !loadingFolderCountPaths.contains(item.path) else { return }
        guard let fileSystem else { return }

        loadingFolderCountPaths.insert(item.path)
        defer { loadingFolderCountPaths.remove(item.path) }

        // Only counted, so not sorted.
        if let entries = try? await fileSystem.contentsOfDirectory(at: item.path) {
            folderItemCounts[item.path] = Self.items(from: entries, hideHiddenFiles: hideHiddenFiles).count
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

    private static func items(from entries: [RemoteFileEntry], hideHiddenFiles: Bool) -> [SMBItem] {
        entries
            .filter { entry in
                guard entry.name != ".", entry.name != ".." else { return false }
                return !hideHiddenFiles || (!entry.name.hasPrefix(".") && !entry.isHidden)
            }
            .map { entry in
                SMBItem(
                    id: entry.path,
                    name: entry.name,
                    path: entry.path,
                    isDirectory: entry.isDirectory,
                    size: entry.size,
                    modificationDate: entry.modificationDate,
                    creationDate: entry.creationDate
                )
            }
    }

    func open(_ item: SMBItem) async throws {
        guard item.isDirectory else { return }
        try await loadDirectory(path: item.path)
    }

    func goUp() async throws {
        guard currentPath != "/", currentPath != rootPath else { return }

        let normalized = currentPath.hasSuffix("/") ? String(currentPath.dropLast()) : currentPath
        let parent = (normalized as NSString).deletingLastPathComponent
        let nextPath = parent.isEmpty ? "/" : parent

        try await loadDirectory(path: nextPath)
    }

    func loadFileData(path: String) async throws -> Data {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }

        return try await fileSystem.readAll(path)
    }

    /// Reads part of a file, e.g. a chunk to send elsewhere.
    func readFile(_ item: SMBItem, range: Range<Int64>) async throws -> Data {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }
        return try await fileSystem.read(item.path, range: range)
    }

    /// The file's size, asked of the server.
    func fileSize(of item: SMBItem) async throws -> Int64 {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }
        return try await fileSystem.size(of: item.path)
    }

    /// Feeds Apple's player the video straight off the share.
    func makeVideoResourceLoader(for item: SMBItem) throws -> RemoteAssetResourceLoader {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }
        let path = item.path
        return RemoteAssetResourceLoader(fileName: item.name, fileSize: item.size ?? 0, configuration: .playback) { range in
            try await fileSystem.read(path, range: range)
        }
    }

    /// A stream that reads the video straight off the share for VLC to play.
    func makeVideoStream(for item: SMBItem) throws -> RemoteFileInputStream {
        guard let fileSystem else {
            throw SMBStoreError.notConnected
        }
        return RemoteFileInputStream(fileSystem: fileSystem, path: item.path, fileSize: item.size ?? 0)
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
