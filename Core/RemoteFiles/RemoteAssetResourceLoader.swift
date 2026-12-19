import AVFoundation
import UniformTypeIdentifiers

/// Lets AVFoundation read a video straight off the server (SMB or SFTP),
/// fetching only the byte ranges it asks for. The asset gets a made-up
/// `unibrow-remote://` URL, so AVFoundation asks this loader for each range it
/// wants, and the loader reads it over the app's connection (same login and
/// encryption as browsing). Nothing is written to disk.
///
/// Used both for thumbnails (usually just the file's index plus one keyframe)
/// and for playback in Apple's player. Bytes are read in fixed-size blocks, and
/// recent blocks are kept, since AVFoundation often asks for overlapping ranges.
/// Two requests for the same block share one read.
nonisolated final class RemoteAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    struct Configuration: Sendable {
        /// Bytes per network read. Data goes to AVFoundation after each block, so
        /// playback can start before a large request finishes.
        var blockSize: Int64
        /// Blocks kept in memory; the least recently used go first.
        var maxCachedBlocks: Int
        /// Give up rather than read more than this, or nil for no limit.
        var maxBytesRead: Int64?

        /// Keeps everything it reads, and stops before pulling most of a huge
        /// file over the network for one frame.
        static let thumbnail = Configuration(blockSize: 512 * 1024, maxCachedBlocks: .max, maxBytesRead: 64 * 1024 * 1024)
        /// Streams the whole file, keeping only the last ~16MB.
        static let playback = Configuration(blockSize: 1024 * 1024, maxCachedBlocks: 16, maxBytesRead: nil)
    }

    /// Reads one byte range of the file.
    typealias RangeReader = @Sendable (Range<Int64>) async throws -> Data

    private static let scheme = "unibrow-remote"

    private let configuration: Configuration
    private let readRange: RangeReader
    private let fileSize: Int64
    private let contentType: String
    private let fileExtension: String
    private let queue = DispatchQueue(label: "unibrow.remote-asset-loader")

    private let lock = NSLock()
    private var blocks: [Int64: Data] = [:]
    /// Cached block indexes, least recently used first.
    private var blockOrder: [Int64] = []
    private var pendingBlocks: [Int64: Task<Data, Error>] = [:]
    private var requestTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var bytesFetched: Int64 = 0
    private var isInvalidated = false

    init(
        fileName: String,
        fileSize: Int64,
        configuration: Configuration,
        readRange: @escaping RangeReader
    ) {
        self.configuration = configuration
        self.readRange = readRange
        self.fileSize = fileSize
        let ext = (fileName as NSString).pathExtension.lowercased()
        self.fileExtension = ext.isEmpty ? "mp4" : ext
        self.contentType = UTType(filenameExtension: fileExtension)?.identifier ?? UTType.mpeg4Movie.identifier
        super.init()
    }

    /// An asset whose bytes come from this loader. The asset only holds the
    /// loader weakly, so keep the loader alive for as long as the asset is used.
    func makeAsset() -> AVURLAsset {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "video"
        components.path = "/\(UUID().uuidString).\(fileExtension)"

        let asset = AVURLAsset(url: components.url!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// Cancels every outstanding read and drops cached bytes. Call once the
    /// asset is no longer needed.
    func invalidate() {
        let tasks: [Task<Void, Never>] = lock.withLock {
            isInvalidated = true
            let tasks = Array(requestTasks.values)
            requestTasks.removeAll()
            pendingBlocks.values.forEach { $0.cancel() }
            pendingBlocks.removeAll()
            blocks.removeAll()
            blockOrder.removeAll()
            return tasks
        }
        tasks.forEach { $0.cancel() }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if lock.withLock({ isInvalidated }) { return false }

        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = fileSize
            info.isByteRangeAccessSupported = true
        }

        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }

        let start = dataRequest.currentOffset
        let end = dataRequest.requestsAllDataToEndOfResource
            ? fileSize
            : min(fileSize, dataRequest.requestedOffset + Int64(dataRequest.requestedLength))

        let request = UncheckedRequest(value: loadingRequest)
        let requestID = ObjectIdentifier(loadingRequest)

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.serve(request, from: start, to: end)
            self.lock.withLock { _ = self.requestTasks.removeValue(forKey: requestID) }
        }

        lock.withLock { requestTasks[requestID] = task }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let task = lock.withLock { requestTasks.removeValue(forKey: ObjectIdentifier(loadingRequest)) }
        task?.cancel()
    }

    // MARK: - Reading

    private func serve(_ request: UncheckedRequest, from start: Int64, to end: Int64) async {
        let blockSize = configuration.blockSize
        do {
            var offset = start
            while offset < end {
                try Task.checkCancellation()

                let index = offset / blockSize
                let block = try await block(index)
                try Task.checkCancellation()
                let blockStart = index * blockSize
                let from = Int(offset - blockStart)
                guard from < block.count else { break } // past the real end of the file

                let to = Int(min(Int64(block.count), end - blockStart))
                let slice = block.subdata(in: from..<to)
                queue.async {
                    if !request.value.isCancelled { request.value.dataRequest?.respond(with: slice) }
                }
                offset += Int64(slice.count)
            }

            queue.async {
                guard !request.value.isCancelled, !request.value.isFinished else { return }
                request.value.finishLoading()
            }
        } catch is CancellationError {
            // AVFoundation cancelled the request, or the loader was invalidated.
        } catch {
            queue.async {
                guard !request.value.isCancelled, !request.value.isFinished else { return }
                request.value.finishLoading(with: error)
            }
        }
    }

    /// A block from memory, or a read that's already under way, or a new read.
    private func block(_ index: Int64) async throws -> Data {
        let blockSize = configuration.blockSize
        let task: Task<Data, Error> = try lock.withLock {
            if isInvalidated { throw CancellationError() }
            if let pending = pendingBlocks[index] {
                return pending
            }
            if let data = blocks[index] {
                markUsed(index)
                return Task { data }
            }

            let lower = index * blockSize
            let upper = min(lower + blockSize, fileSize)
            if let maxBytesRead = configuration.maxBytesRead, bytesFetched + (upper - lower) > maxBytesRead {
                throw ReadLimitExceeded()
            }
            bytesFetched += upper - lower

            let readRange = readRange
            let task = Task<Data, Error> {
                try await readRange(lower..<upper)
            }
            pendingBlocks[index] = task
            return task
        }

        // A read in progress finishes even if its request is cancelled; the
        // request notices once this block arrives (at most one block late).
        let result = await task.result
        lock.withLock {
            if case .success(let data) = result, !isInvalidated, blocks[index] == nil {
                blocks[index] = data
                markUsed(index)
                while blockOrder.count > configuration.maxCachedBlocks {
                    blocks[blockOrder.removeFirst()] = nil
                }
            }
            pendingBlocks[index] = nil
        }
        return try result.get()
    }

    /// Moves a cached block to the most recently used end. Call with `lock` held.
    private func markUsed(_ index: Int64) {
        if let position = blockOrder.lastIndex(of: index) {
            blockOrder.remove(at: position)
        }
        blockOrder.append(index)
    }
}

/// Thrown instead of reading past `maxBytesRead` of one video.
private nonisolated struct ReadLimitExceeded: Error {}

/// AVAssetResourceLoadingRequest isn't Sendable; it's only ever touched on the
/// loader's serial queue after being handed off.
private nonisolated struct UncheckedRequest: @unchecked Sendable {
    let value: AVAssetResourceLoadingRequest
}
