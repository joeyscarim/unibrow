import Foundation

/// A seekable input stream that reads a file off the server (SMB or SFTP) a
/// chunk at a time, so VLC can start playing right away instead of waiting for
/// the whole file to download.
///
/// Reads go through the app's own connection, so they use the same login and
/// encryption as browsing. Chunks are only kept in memory; nothing is written
/// to disk.
///
/// VLC calls `read` and the seek property from its own input thread and expects
/// them to block, so each read waits on a semaphore for the async network read.
nonisolated final class RemoteFileInputStream: InputStream, @unchecked Sendable {
    private let chunkSize: Int64
    /// How many chunks past the current one to fetch in the background.
    private let readAheadChunks: Int64
    /// Chunks kept around the read position (behind plus ahead), ~16MB for playback.
    private static let maxCachedChunks = 8
    private static let readTimeout: DispatchTimeInterval = .seconds(30)

    private let fileSystem: any RemoteFileSystem
    private let path: String
    private let fileSize: Int64
    private let sharedChunks: SharedChunks?

    private let lock = NSLock()
    private var offset: Int64 = 0
    private var status: Stream.Status = .notOpen
    private var lastError: Error?
    private var chunks: [Int64: Data] = [:]
    private var pending: [Int64: PendingChunk] = [:]
    /// Set when the player is closing, so a read waiting on the network gives up.
    private var isCancelled = false
    /// VLC only keeps an unretained pointer to the stream, and it calls `close`
    /// from its own thread some time after playback is stopped. The stream holds
    /// itself from `open` to `close` so it's still alive when that happens.
    private var keepAlive: RemoteFileInputStream?

    /// One in-flight network read that any number of readers can wait on.
    private final class PendingChunk: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, Error>?
        var task: Task<Void, Never>?
    }

    /// The defaults suit playback. Grabbing a single frame for a thumbnail wants
    /// small chunks and no read-ahead, so it doesn't pull megabytes it won't use.
    init(
        fileSystem: any RemoteFileSystem,
        path: String,
        fileSize: Int64,
        chunkSize: Int64 = 2 * 1024 * 1024,
        readAheadChunks: Int64 = 2,
        sharedChunks: SharedChunks? = nil
    ) {
        self.fileSystem = fileSystem
        self.sharedChunks = sharedChunks
        self.path = path
        self.fileSize = fileSize > 0 ? fileSize : .max
        self.chunkSize = max(chunkSize, 64 * 1024)
        self.readAheadChunks = max(readAheadChunks, 0)
        super.init(data: Data())
    }

    // MARK: - Stream state

    override func open() {
        lock.withLock {
            if status == .notOpen {
                status = .open
                keepAlive = self
            }
        }
    }

    override func close() {
        let (toCancel, released): ([PendingChunk], RemoteFileInputStream?) = lock.withLock {
            status = .closed
            isCancelled = true
            chunks.removeAll()
            let inFlight = Array(pending.values)
            pending.removeAll()
            let released = keepAlive
            keepAlive = nil
            return (inFlight, released)
        }
        toCancel.forEach { $0.task?.cancel() }
        _ = released // dropped here, outside the lock
    }

    /// Makes any read in progress fail right away, so VLC can stop quickly
    /// instead of waiting on the network. VLC still calls `close` afterwards.
    func cancel() {
        let toCancel: [PendingChunk] = lock.withLock {
            isCancelled = true
            return Array(pending.values)
        }
        toCancel.forEach { $0.task?.cancel() }
    }

    override var streamStatus: Stream.Status {
        lock.withLock { status }
    }

    override var streamError: Error? {
        lock.withLock { lastError }
    }

    override var hasBytesAvailable: Bool {
        lock.withLock { status == .open && offset < fileSize }
    }

    override func getBuffer(
        _ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
        length len: UnsafeMutablePointer<Int>
    ) -> Bool {
        false
    }

    override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
    override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}

    // MARK: - Seeking

    override func property(forKey key: Stream.PropertyKey) -> Any? {
        guard key == .fileCurrentOffsetKey else { return nil }
        return lock.withLock { NSNumber(value: offset) }
    }

    override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool {
        guard key == .fileCurrentOffsetKey,
              let value = (property as? NSNumber)?.int64Value,
              value >= 0 else {
            return false
        }
        lock.withLock { offset = value }
        return true
    }

    // MARK: - Reading

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard len > 0 else { return 0 }

        let (start, canRead): (Int64, Bool) = lock.withLock { (offset, status == .open && !isCancelled) }
        guard canRead else { return -1 }
        guard start < fileSize else { return 0 }

        let index = start / chunkSize
        let chunk: Data
        do {
            chunk = try loadChunk(index)
        } catch {
            lock.withLock {
                lastError = error
                if status == .open { status = .error }
            }
            return -1
        }

        prefetch(after: index)

        let offsetInChunk = Int(start - index * chunkSize)
        guard offsetInChunk < chunk.count else { return 0 } // past the real end of file

        let count = min(len, chunk.count - offsetInChunk)
        chunk.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            buffer.update(from: base + offsetInChunk, count: count)
        }

        lock.withLock { offset = start + Int64(count) }
        return count
    }

    /// Returns a cached chunk, or starts (or joins) its network read and waits for it.
    private func loadChunk(_ index: Int64) throws -> Data {
        let (cached, waiter): (Data?, PendingChunk?) = lock.withLock {
            if let data = chunks[index] {
                return (data, nil)
            }
            return (nil, pending[index] ?? startFetch(index))
        }

        if let cached { return cached }
        guard let waiter else { throw StreamTimeoutError() }

        // Wait in short slices so a cancel (the player closing) is noticed quickly.
        let deadline = DispatchTime.now() + Self.readTimeout
        while waiter.done.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
            if lock.withLock({ isCancelled }) { throw CancellationError() }
            if DispatchTime.now() >= deadline { throw StreamTimeoutError() }
        }
        // Pass the signal on so anyone else waiting on this chunk wakes too.
        waiter.done.signal()
        return try (waiter.result ?? .failure(StreamTimeoutError())).get()
    }

    private func prefetch(after index: Int64) {
        lock.withLock {
            guard status == .open, !isCancelled else { return }

            for next in stride(from: index + 1, through: index + readAheadChunks, by: 1) {
                guard next * chunkSize < fileSize else { break }
                if chunks[next] == nil && pending[next] == nil {
                    _ = startFetch(next)
                }
            }

            // Drop chunks far from the read position to cap memory.
            if chunks.count > Self.maxCachedChunks {
                let far = chunks.keys
                    .sorted { abs($0 - index) > abs($1 - index) }
                    .prefix(chunks.count - Self.maxCachedChunks)
                far.forEach { chunks[$0] = nil }
            }
        }
    }

    /// Starts a network read for a chunk. Must be called with `lock` held.
    private func startFetch(_ index: Int64) -> PendingChunk {
        let pendingChunk = PendingChunk()
        pending[index] = pendingChunk

        let lower = index * chunkSize
        let upper = min(lower + chunkSize, fileSize)
        let fileSystem = fileSystem
        let path = path
        let sharedChunks = sharedChunks

        pendingChunk.task = Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Data, Error>
            if let shared = sharedChunks?[index] {
                result = .success(shared)
            } else {
                do {
                    let data = try await fileSystem.read(path, range: lower..<upper)
                    sharedChunks?[index] = data
                    result = .success(data)
                } catch {
                    result = .failure(error)
                }
            }

            if let self {
                self.lock.withLock {
                    if case .success(let data) = result, self.status == .open {
                        self.chunks[index] = data
                    }
                    if self.pending[index] === pendingChunk {
                        self.pending[index] = nil
                    }
                }
            }

            pendingChunk.result = result
            pendingChunk.done.signal()
        }

        return pendingChunk
    }
}

/// Chunks of one file shared by several streams over it (each opened with the
/// same chunk size), so a second pass over the file doesn't read it again.
nonisolated final class SharedChunks: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Int64: Data] = [:]

    subscript(index: Int64) -> Data? {
        get { lock.withLock { chunks[index] } }
        set { lock.withLock { chunks[index] = newValue } }
    }
}

/// The server didn't answer a read in time.
nonisolated struct StreamTimeoutError: LocalizedError {
    var errorDescription: String? { "The server took too long to send the video." }
}
