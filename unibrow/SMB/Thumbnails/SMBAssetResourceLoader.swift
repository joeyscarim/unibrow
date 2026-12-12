import AVFoundation
import UniformTypeIdentifiers

/// Lets AVFoundation read a video straight off the SMB share, fetching only the
/// byte ranges it asks for. For a thumbnail that's usually the file's index
/// (wherever it sits in the file) plus one keyframe: a few hundred KB to a few
/// MB, instead of downloading a big chunk of the file up front.
///
/// Bytes are fetched in fixed-size blocks and kept for the life of the loader,
/// since AVFoundation often asks for overlapping ranges.
nonisolated final class SMBAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "unibrow-smb"
    private static let blockSize: Int64 = 512 * 1024
    /// Give up rather than pull most of a huge file over the network.
    private static let maxBytes: Int64 = 64 * 1024 * 1024

    /// Reads one byte range of the file (an SMB read in the app).
    typealias RangeReader = @Sendable (Range<Int64>) async throws -> Data

    private let readRange: RangeReader
    private let fileSize: Int64
    private let contentType: String
    private let fileExtension: String
    private let queue = DispatchQueue(label: "unibrow.smb-asset-loader")

    private let lock = NSLock()
    private var blocks: [Int64: Data] = [:]
    private var pendingBlocks: [Int64: Task<Data, Error>] = [:]
    private var requestTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var bytesFetched: Int64 = 0
    private var isInvalidated = false

    init(fileName: String, fileSize: Int64, readRange: @escaping RangeReader) {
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

    /// Cancels every outstanding read. Call once the asset is no longer needed.
    func invalidate() {
        let tasks: [Task<Void, Never>] = lock.withLock {
            isInvalidated = true
            let tasks = Array(requestTasks.values)
            requestTasks.removeAll()
            pendingBlocks.values.forEach { $0.cancel() }
            pendingBlocks.removeAll()
            blocks.removeAll()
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
        do {
            var offset = start
            while offset < end {
                try Task.checkCancellation()

                let index = offset / Self.blockSize
                let block = try await block(index)
                let blockStart = index * Self.blockSize
                let from = Int(offset - blockStart)
                guard from < block.count else { break } // past the real end of the file

                let to = Int(min(Int64(block.count), end - blockStart))
                let slice = block.subdata(in: from..<to)
                queue.async { request.value.dataRequest?.respond(with: slice) }
                offset += Int64(slice.count)
            }

            queue.async {
                if !request.value.isCancelled { request.value.finishLoading() }
            }
        } catch {
            queue.async {
                if !request.value.isCancelled { request.value.finishLoading(with: error) }
            }
        }
    }

    /// A block from memory, or a read that's already under way, or a new read.
    private func block(_ index: Int64) async throws -> Data {
        let task: Task<Data, Error> = try lock.withLock {
            if isInvalidated { throw CancellationError() }
            if let pending = pendingBlocks[index] {
                return pending
            }

            let lower = index * Self.blockSize
            let upper = min(lower + Self.blockSize, fileSize)
            if let data = blocks[index] {
                return Task { data }
            }
            guard bytesFetched + (upper - lower) <= Self.maxBytes else {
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

        // An SMB read can't be interrupted; a cancelled request notices once
        // this block arrives (at most one block late).
        let result = await task.result
        lock.withLock {
            if case .success(let data) = result, !isInvalidated { blocks[index] = data }
            pendingBlocks[index] = nil
        }
        return try result.get()
    }
}

/// Thrown instead of reading past `maxBytes` of one video.
private nonisolated struct ReadLimitExceeded: Error {}

/// AVAssetResourceLoadingRequest isn't Sendable; it's only ever touched on the
/// loader's serial queue after being handed off.
private nonisolated struct UncheckedRequest: @unchecked Sendable {
    let value: AVAssetResourceLoadingRequest
}
