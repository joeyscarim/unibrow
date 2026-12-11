import Foundation
import AMSMB2

/// A seekable input stream that reads a file off the SMB share a chunk at a
/// time, so VLC can start playing right away instead of waiting for the whole
/// file to download.
///
/// Reads go through the app's own SMB connection, so they use the same login
/// and encryption setting as browsing. Chunks are only kept in memory; nothing
/// is written to disk.
///
/// VLC calls `read` and the seek property from its own input thread and expects
/// them to block, so each read waits on a semaphore for the async SMB read.
nonisolated final class SMBFileInputStream: InputStream, @unchecked Sendable {
    private static let chunkSize: Int64 = 2 * 1024 * 1024
    /// How many chunks past the current one to fetch in the background.
    private static let readAheadChunks: Int64 = 2
    /// Chunks kept around the read position (behind plus ahead), ~16MB.
    private static let maxCachedChunks = 8
    private static let readTimeout: DispatchTimeInterval = .seconds(30)

    private let client: SMB2Manager
    private let path: String
    private let fileSize: Int64

    private let lock = NSLock()
    private var offset: Int64 = 0
    private var status: Stream.Status = .notOpen
    private var lastError: Error?
    private var chunks: [Int64: Data] = [:]
    private var pending: [Int64: PendingChunk] = [:]

    /// One in-flight SMB read that any number of readers can wait on.
    private final class PendingChunk: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, Error>?
        var task: Task<Void, Never>?
    }

    init(client: SMB2Manager, path: String, fileSize: Int64) {
        self.client = client
        self.path = path
        self.fileSize = fileSize > 0 ? fileSize : .max
        super.init(data: Data())
    }

    // MARK: - Stream state

    override func open() {
        lock.withLock {
            if status == .notOpen { status = .open }
        }
    }

    override func close() {
        let toCancel: [PendingChunk] = lock.withLock {
            status = .closed
            chunks.removeAll()
            let inFlight = Array(pending.values)
            pending.removeAll()
            return inFlight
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

        let start: Int64 = lock.withLock { offset }
        guard streamStatus == .open else { return -1 }
        guard start < fileSize else { return 0 }

        let index = start / Self.chunkSize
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

        let offsetInChunk = Int(start - index * Self.chunkSize)
        guard offsetInChunk < chunk.count else { return 0 } // past the real end of file

        let count = min(len, chunk.count - offsetInChunk)
        chunk.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            buffer.update(from: base + offsetInChunk, count: count)
        }

        lock.withLock { offset = start + Int64(count) }
        return count
    }

    /// Returns a cached chunk, or starts (or joins) its SMB read and waits for it.
    private func loadChunk(_ index: Int64) throws -> Data {
        let (cached, waiter): (Data?, PendingChunk?) = lock.withLock {
            if let data = chunks[index] {
                return (data, nil)
            }
            return (nil, pending[index] ?? startFetch(index))
        }

        if let cached { return cached }
        guard let waiter else { throw SMBStreamTimeoutError() }

        guard waiter.done.wait(timeout: .now() + Self.readTimeout) == .success else {
            throw SMBStreamTimeoutError()
        }
        // Pass the signal on so anyone else waiting on this chunk wakes too.
        waiter.done.signal()
        return try (waiter.result ?? .failure(SMBStreamTimeoutError())).get()
    }

    private func prefetch(after index: Int64) {
        lock.withLock {
            guard status == .open else { return }

            for next in (index + 1)...(index + Self.readAheadChunks) {
                guard next * Self.chunkSize < fileSize else { break }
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

    /// Starts an SMB read for a chunk. Must be called with `lock` held.
    private func startFetch(_ index: Int64) -> PendingChunk {
        let pendingChunk = PendingChunk()
        pending[index] = pendingChunk

        let lower = index * Self.chunkSize
        let upper = min(lower + Self.chunkSize, fileSize)
        let client = client
        let path = path

        pendingChunk.task = Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Data, Error>
            do {
                result = .success(try await client.contents(atPath: path, range: lower..<upper))
            } catch {
                result = .failure(error)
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

/// The SMB server didn't answer a read in time.
nonisolated struct SMBStreamTimeoutError: LocalizedError {
    var errorDescription: String? { "The server took too long to send the video." }
}
