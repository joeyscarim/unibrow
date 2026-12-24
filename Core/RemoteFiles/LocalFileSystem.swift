import Foundation
import QuickLookThumbnailing
import os

/// A folder on this device as a `RemoteFileSystem`: one picked from the Files
/// app on iPhone, or the folder a transfer reads from or writes to on the Mac.
/// Paths run from the folder's top: "/" is the folder itself, "/Trips/a.jpg" a
/// file inside.
///
/// The folder can be in iCloud Drive or another app's storage, where a file
/// may not be on this device yet. Reading one downloads it first, through
/// `NSFileCoordinator`, which asks iCloud or the app for it. Thumbnails of
/// those come from the system instead (`thumbnailWithoutDownloading`), so
/// opening a folder of photos doesn't download them all.
nonisolated final class LocalFileSystem: RemoteFileSystem, @unchecked Sendable {
    let rootURL: URL
    private let isAccessingRoot: Bool
    private let isClosed = OSAllocatedUnfairLock(initialState: false)
    /// Files known to be on this device, so only a file's first read waits
    /// on the coordinator.
    private let downloadedPaths = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    private static let entryKeys: [URLResourceKey] = [
        .isDirectoryKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey,
        .isSymbolicLinkKey, .isRegularFileKey,
    ]

    /// Starts using the folder at `rootURL`, which came from the folder picker
    /// or a bookmark of it. `close()` gives the access back.
    init(rootURL: URL) {
        self.rootURL = rootURL
        isAccessingRoot = rootURL.startAccessingSecurityScopedResource()
    }

    deinit {
        if isAccessingRoot, !isClosed.withLock({ $0 }) {
            rootURL.stopAccessingSecurityScopedResource()
        }
    }

    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry] {
        try checkOpen()
        let folderURL = url(for: path)
        return try await Self.offMain {
            try FileManager.default
                .contentsOfDirectory(at: folderURL, includingPropertiesForKeys: Self.entryKeys)
                .map { Self.entry(for: $0, path: RemotePath.join(path, Self.shownName(of: $0))) }
        }
    }

    func read(_ path: String, range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        try checkOpen()
        let fileURL = try await downloadedURL(for: path)
        return try await Self.offMain {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(range.lowerBound))
            return try handle.read(upToCount: Int(range.count)) ?? Data()
        }
    }

    func size(of path: String) async throws -> Int64 {
        try checkOpen()
        let fileURL = url(for: path)
        return try await Self.offMain {
            Int64(try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
    }

    func createDirectory(at path: String) async throws {
        try checkOpen()
        let folderURL = url(for: path)
        try await Self.coordinate(.writingIntent(with: folderURL)) { url in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
    }

    /// Reading a file here doesn't hold anything up, so one is enough.
    func makeParallelConnection() async throws -> any RemoteFileSystem {
        self
    }

    // MARK: Changing files
    //
    // These go straight to the disk. They're for folders that are really on
    // this device (a Mac's Downloads, a temporary folder); they don't wait on
    // iCloud the way reads do.

    func entry(at path: String) async throws -> RemoteFileEntry? {
        try checkOpen()
        let fileURL = url(for: path)
        return try await Self.offMain {
            // Follows links, so a link to nothing counts as nothing.
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            return Self.entry(for: fileURL, path: path)
        }
    }

    func openForWriting(_ path: String, replacing existingPath: String?) async throws -> any RemoteFileWriter {
        try checkOpen()
        let fileURL = url(for: path)
        let existingURL = existingPath.map { url(for: $0) }
        return try await Self.offMain {
            // Who may read, change and run the file being replaced. Only
            // those nine bits: a set-user-ID bit isn't something to hand on.
            var permissions: mode_t?
            var existing = stat()
            if let existingURL, stat(existingURL.path, &existing) == 0 {
                permissions = existing.st_mode & 0o777
            }

            // Whatever an earlier try left goes first, and then the file has
            // to be new. If something is still there the open fails rather
            // than writing into it: a link left under this name could point
            // anywhere.
            if unlink(fileURL.path) != 0, errno != ENOENT { throw Self.posixError(at: fileURL) }
            let descriptor = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, permissions ?? 0o666)
            guard descriptor >= 0 else { throw Self.posixError(at: fileURL) }
            // The umask may have held some back.
            if let permissions { fchmod(descriptor, permissions) }
            return LocalFileWriter(handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
        }
    }

    func removeFile(at path: String) async throws {
        try checkOpen()
        let fileURL = url(for: path)
        try await Self.offMain {
            // unlink never removes a folder, and removes a link rather than
            // what it points at.
            guard unlink(fileURL.path) == 0 else { throw Self.posixError(at: fileURL) }
        }
    }

    func removeDirectory(at path: String) async throws {
        try checkOpen()
        let folderURL = url(for: path)
        try await Self.offMain {
            // rmdir only removes an empty folder.
            guard rmdir(folderURL.path) == 0 else { throw Self.posixError(at: folderURL) }
        }
    }

    func moveItem(at path: String, to newPath: String) async throws {
        try checkOpen()
        let fromURL = url(for: path)
        let toURL = url(for: newPath)
        try await Self.offMain {
            // Fails if something is already at `toURL`.
            try FileManager.default.moveItem(at: fromURL, to: toURL)
        }
    }

    func setModificationDate(_ date: Date, of path: String) async throws {
        try checkOpen()
        let fileURL = url(for: path)
        try await Self.offMain {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: fileURL.path)
        }
    }

    private static func posixError(at url: URL) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: url.path])
    }

    func close() async {
        let wasClosed = isClosed.withLock { closed in
            defer { closed = true }
            return closed
        }
        if !wasClosed, isAccessingRoot {
            rootURL.stopAccessingSecurityScopedResource()
        }
    }

    func thumbnailWithoutDownloading(at path: String, maxPixelSize: Int) async throws -> CGImage? {
        try checkOpen()
        let fileURL = url(for: path)
        guard await !Self.isOnDevice(fileURL) else { return nil }

        let request = QLThumbnailGenerator.Request(
            fileAt: fileURL,
            size: CGSize(width: maxPixelSize, height: maxPixelSize),
            scale: 1,
            representationTypes: .thumbnail
        )
        let pending = UncheckedSendable(request)
        return try await withTaskCancellationHandler {
            try await QLThumbnailGenerator.shared.generateBestRepresentation(for: pending.value).cgImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(pending.value)
        }
    }

    // MARK: - Paths

    /// The file at `path` under the folder. Never above it: ".." is dropped.
    func url(for path: String) -> URL {
        path.split(separator: "/").reduce(rootURL) { url, part in
            part == "." || part == ".." ? url : url.appendingPathComponent(String(part))
        }
    }

    /// Older iCloud stand-ins for files not downloaded: ".a.jpg.icloud".
    private static func isPlaceholder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > ".icloud".count + 1
    }

    /// The name to list a file under. For an iCloud stand-in that's the real
    /// name, which opens (and downloads) the file.
    private static func shownName(of url: URL) -> String {
        let name = url.lastPathComponent
        return isPlaceholder(url) ? String(name.dropFirst().dropLast(".icloud".count)) : name
    }

    private static func entry(for url: URL, path: String) -> RemoteFileEntry {
        let isPlaceholder = isPlaceholder(url)
        var values = try? url.resourceValues(forKeys: Set(entryKeys))

        // A link's own values don't say what it points at, so look that up to
        // tell folders from files.
        let isLink = values?.isSymbolicLink ?? false
        if isLink, let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Set(entryKeys)) {
            values = target
        }
        let isDirectory = values?.isDirectory ?? false

        return RemoteFileEntry(
            name: RemotePath.name(of: path),
            path: path,
            isDirectory: isDirectory,
            isHidden: isPlaceholder ? false : values?.isHidden ?? false,
            size: isPlaceholder ? nil : values?.fileSize.map(Int64.init),
            modificationDate: values?.contentModificationDate,
            creationDate: values?.creationDate,
            isSymbolicLink: isLink,
            isSpecial: !isPlaceholder && !isDirectory && values?.isRegularFile == false
        )
    }

    // MARK: - Downloading

    /// The file at `path`, downloaded to this device first if it's only in
    /// iCloud or another app's storage. Off the caller's actor (the main one,
    /// from Files), since asking for the download can block.
    @concurrent
    private func downloadedURL(for path: String) async throws -> URL {
        let fileURL = url(for: path)
        if downloadedPaths.withLock({ $0.contains(path) }) {
            return fileURL
        }
        // A file already here is read as it is. Asking the system to download
        // one is a call that waits for its file provider to answer, and blocks
        // a thread while it does, so it's only made for a file that needs it.
        guard await !Self.isOnDevice(fileURL) else {
            _ = downloadedPaths.withLock { $0.insert(path) }
            return fileURL
        }
        // A coordinated read waits for the file to be here, downloading it if
        // it isn't. Starting the download first doesn't hurt and can be quicker.
        try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
        try await Self.coordinate(.readingIntent(with: fileURL)) { _ in }
        _ = downloadedPaths.withLock { $0.insert(path) }
        return fileURL
    }

    /// False for a file in iCloud (or another app's storage) that hasn't been
    /// downloaded. Anything else counts as here. Off the caller's actor: Files
    /// asks for every tile, and the answer can come from another process.
    @concurrent
    private static func isOnDevice(_ url: URL) async -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true,
              let status = values.ubiquitousItemDownloadingStatus
        else {
            return true
        }
        return status == .current || status == .downloaded
    }

    private static let coordinationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "unibrow.files-app"
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    /// Runs `body` once iOS says the file is ready for it (downloaded, for a
    /// read), without tying up a thread while it waits. Cancelling the task
    /// gives up waiting.
    private static func coordinate(
        _ intent: NSFileAccessIntent,
        _ body: @escaping @Sendable (URL) throws -> Void
    ) async throws {
        let coordinator = UncheckedSendable(NSFileCoordinator())
        let intent = UncheckedSendable(intent)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                coordinator.value.coordinate(with: [intent.value], queue: coordinationQueue) { error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    do {
                        try body(intent.value.url)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            // Safe from any thread.
            coordinator.value.cancel()
        }
        try Task.checkCancellation()
    }

    // MARK: - Helpers

    private func checkOpen() throws {
        if isClosed.withLock({ $0 }) { throw RemoteFileSystemError.closed }
    }

    /// Runs file system work off the caller's actor (the main one, from Files).
    @concurrent
    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try work()
    }
}

/// A file on this device being written.
private nonisolated final class LocalFileWriter: RemoteFileWriter, @unchecked Sendable {
    private let handle: FileHandle
    /// One write at a time: seeking then writing isn't safe from two threads.
    private let lock = NSLock()

    init(handle: FileHandle) {
        self.handle = handle
    }

    @concurrent
    func write(_ data: Data, at offset: Int64) async throws {
        try Task.checkCancellation()
        try lock.withLock {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: data)
        }
    }

    func close() async throws {
        try lock.withLock { try handle.close() }
    }
}

/// Hands a value to cancellation handlers. Only for ones whose methods used
/// there (cancelling) are safe from any thread.
private nonisolated struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
