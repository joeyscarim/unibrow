import Foundation
import QuickLookThumbnailing
import os

/// A folder from the Files app as a `RemoteFileSystem`. Paths run from the
/// folder's top: "/" is the folder itself, "/Trips/a.jpg" a file inside.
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
                .map { Self.entry(for: $0, in: path) }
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
        guard !Self.isOnDevice(fileURL) else { return nil }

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

    private static func entry(for url: URL, in folder: String) -> RemoteFileEntry {
        var name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: Set(entryKeys))

        // Older iCloud stand-ins for files not downloaded: ".a.jpg.icloud".
        // The real name opens (and downloads) the file.
        let isPlaceholder = name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > ".icloud".count + 1
        if isPlaceholder {
            name = String(name.dropFirst().dropLast(".icloud".count))
        }

        return RemoteFileEntry(
            name: name,
            path: folder.hasSuffix("/") ? folder + name : folder + "/" + name,
            isDirectory: values?.isDirectory ?? false,
            isHidden: isPlaceholder ? false : values?.isHidden ?? false,
            size: isPlaceholder ? nil : values?.fileSize.map(Int64.init),
            modificationDate: values?.contentModificationDate,
            creationDate: values?.creationDate
        )
    }

    // MARK: - Downloading

    /// The file at `path`, downloaded to this device first if it's only in
    /// iCloud or another app's storage.
    private func downloadedURL(for path: String) async throws -> URL {
        let fileURL = url(for: path)
        if downloadedPaths.withLock({ $0.contains(path) }) {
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
    /// downloaded. Anything else counts as here.
    private static func isOnDevice(_ url: URL) -> Bool {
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

/// Hands a value to cancellation handlers. Only for ones whose methods used
/// there (cancelling) are safe from any thread.
private nonisolated struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
