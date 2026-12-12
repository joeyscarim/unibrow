import Foundation
import Combine
import Citadel
import NIOCore

/// One file being sent: either copied through the phone (`start`), or sent
/// directly by the source machine while the phone watches (`watch`).
///
/// Through the phone:
/// The file is read from SMB a chunk at a time and written to a hidden partial
/// file on the server, which is renamed into place once complete, so a
/// cancelled or failed transfer never leaves a half-written file under the
/// real name. The next SMB read runs while the current chunk is written, and
/// each chunk is written as several pieces at once, since SFTP waits for a
/// reply to every small write.
@MainActor
final class FileTransfer: ObservableObject {
    enum Phase: Equatable {
        case running
        case finished
        case failed(String)
        case cancelled
    }

    enum Route: Equatable {
        case throughPhone
        /// The source machine sends it straight to the destination.
        case direct(from: String)
    }

    /// A transfer running on the source machine, as the phone sees it.
    struct DirectJob {
        enum Status: Equatable {
            case running
            case finished
            case failed(String)
        }

        var poll: () async throws -> Status
        /// How much has arrived so far, or nil if it can't tell.
        var progress: () async -> Int64?
        /// Stops the job and removes anything half-written.
        var cancel: () async -> Void
        /// Removes the job's files once it's over.
        var cleanUp: () async -> Void
    }

    @Published private(set) var phase: Phase = .running
    @Published private(set) var sentBytes: Int64 = 0
    @Published private(set) var bytesPerSecond: Double = 0

    let fileName: String
    let totalBytes: Int64
    /// e.g. "MacBook · ~/Downloads"
    let destinationDescription: String
    let route: Route

    private static let readChunkSize: Int64 = 4 * 1024 * 1024
    private static let writePieceSize = 512 * 1024

    private var task: Task<Void, Never>?
    private var directJob: DirectJob?

    init(fileName: String, totalBytes: Int64, destinationDescription: String, route: Route = .throughPhone) {
        self.fileName = fileName
        self.totalBytes = totalBytes
        self.destinationDescription = destinationDescription
        self.route = route
    }

    var isDirect: Bool {
        if case .direct = route { true } else { false }
    }

    var fractionComplete: Double {
        totalBytes > 0 ? min(Double(sentBytes) / Double(totalBytes), 1) : (phase == .finished ? 1 : 0)
    }

    /// - Parameters:
    ///   - read: reads a byte range of the source file.
    ///   - destinationPath: full path of the finished file on the server.
    ///   - replaceExisting: delete a file already at `destinationPath` first.
    func start(
        read: @escaping (Range<Int64>) async throws -> Data,
        sftp: SFTPClient,
        destinationPath: String,
        replaceExisting: Bool
    ) {
        let folder = (destinationPath as NSString).deletingLastPathComponent
        let name = (destinationPath as NSString).lastPathComponent
        let partialPath = SFTPSession.join(folder, ".\(name).unibrow-partial")
        let total = totalBytes

        task = Task { [weak self] in
            let started = Date()
            var file: SFTPFile?

            do {
                let openedFile = try await sftp.openFile(filePath: partialPath, flags: [.write, .create, .truncate])
                file = openedFile
                let writer = UncheckedSFTPFile(file: openedFile)

                var offset: Int64 = 0
                var nextRead: Task<Data, Error>? = total > 0
                    ? Task { try await read(0..<min(Self.readChunkSize, total)) }
                    : nil

                while let readTask = nextRead {
                    let data = try await readTask.value
                    try Task.checkCancellation()
                    guard !data.isEmpty else { break }

                    let nextOffset = offset + Int64(data.count)
                    nextRead = nextOffset < total
                        ? Task { try await read(nextOffset..<min(nextOffset + Self.readChunkSize, total)) }
                        : nil

                    try await Self.write(data, at: offset, to: writer)
                    offset = nextOffset

                    if let self {
                        self.sentBytes = offset
                        let elapsed = Date().timeIntervalSince(started)
                        if elapsed > 0.5 { self.bytesPerSecond = Double(offset) / elapsed }
                    }
                }

                try await openedFile.close()
                file = nil

                if replaceExisting {
                    try? await sftp.remove(at: destinationPath)
                }
                try await sftp.rename(at: partialPath, to: destinationPath)
                self?.phase = .finished
            } catch {
                try? await file?.close()
                try? await sftp.remove(at: partialPath)

                if Task.isCancelled || error is CancellationError {
                    self?.phase = .cancelled
                } else {
                    self?.phase = .failed(SSHSession.describe(error))
                }
            }
        }
    }

    /// Follows a direct transfer until it's over, checking once a second.
    func watch(_ job: DirectJob) {
        directJob = job
        let total = totalBytes

        task = Task { [weak self] in
            var firstSample: (date: Date, bytes: Int64)?
            var failuresInARow = 0

            while !Task.isCancelled {
                do {
                    let status = try await job.poll()
                    failuresInARow = 0
                    guard !Task.isCancelled else { return }

                    switch status {
                    case .running:
                        if let arrived = await job.progress(), let self {
                            self.sentBytes = min(arrived, total)
                            if let firstSample {
                                let elapsed = Date().timeIntervalSince(firstSample.date)
                                if elapsed > 1.5 {
                                    self.bytesPerSecond = Double(arrived - firstSample.bytes) / elapsed
                                }
                            } else {
                                firstSample = (Date(), arrived)
                            }
                        }
                    case .finished:
                        self?.sentBytes = total
                        self?.phase = .finished
                        await job.cleanUp()
                        return
                    case .failed(let message):
                        self?.phase = .failed(message)
                        await job.cleanUp()
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    failuresInARow += 1
                    if failuresInARow >= 5 {
                        self?.phase = .failed("Lost touch with the computer copying it, so it may still be going. "
                                              + SSHSession.describe(error))
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Stops the transfer. A direct transfer is stopped on the source machine too.
    func cancel() {
        task?.cancel()
        if let directJob, phase == .running {
            phase = .cancelled
            Task { await directJob.cancel() }
        }
    }

    /// Stops following a direct transfer without stopping it, e.g. when the
    /// sheet closes. A transfer through the phone can't outlive the phone, so
    /// it's cancelled.
    func stopWatching() {
        if isDirect {
            task?.cancel()
        } else {
            cancel()
        }
    }

    /// Writes a chunk as several pieces in parallel.
    private static func write(_ data: Data, at offset: Int64, to writer: UncheckedSFTPFile) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            var start = 0
            while start < data.count {
                let end = min(start + writePieceSize, data.count)
                let piece = ByteBuffer(bytes: data[data.startIndex + start ..< data.startIndex + end])
                let pieceOffset = UInt64(offset) + UInt64(start)
                group.addTask {
                    try await writer.file.write(piece, at: pieceOffset)
                }
                start = end
            }
            try await group.waitForAll()
        }
    }
}

/// `SFTPFile` isn't marked Sendable, but its writes are independent requests
/// on the SFTP channel, so writing different ranges at once is safe.
private struct UncheckedSFTPFile: @unchecked Sendable {
    let file: SFTPFile
}
