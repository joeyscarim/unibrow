import Foundation
import Combine
import Citadel
import NIOCore

/// Copies one file from the SMB share to an SFTP server, through the phone.
///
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

    @Published private(set) var phase: Phase = .running
    @Published private(set) var sentBytes: Int64 = 0
    @Published private(set) var bytesPerSecond: Double = 0

    let fileName: String
    let totalBytes: Int64
    /// e.g. "MacBook · ~/Downloads"
    let destinationDescription: String

    private static let readChunkSize: Int64 = 4 * 1024 * 1024
    private static let writePieceSize = 512 * 1024

    private var task: Task<Void, Never>?

    init(fileName: String, totalBytes: Int64, destinationDescription: String) {
        self.fileName = fileName
        self.totalBytes = totalBytes
        self.destinationDescription = destinationDescription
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

    func cancel() {
        task?.cancel()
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
