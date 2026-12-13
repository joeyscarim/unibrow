import Citadel
import Foundation
import NIOCore

/// An SFTP connection (Citadel) as a `RemoteFileSystem`.
///
/// SFTP answers each request separately and caps how much one read returns, so
/// a read is split into pieces with several in flight at once. One connection
/// handles many requests in parallel, so `makeParallelConnection` returns it.
/// Recently read files stay open, so reading a video a block at a time doesn't
/// reopen it for every block.
nonisolated final class SFTPFileSystem: RemoteFileSystem, @unchecked Sendable {
    /// Bytes asked for per SFTP read. OpenSSH answers up to 256KB; 64KB keeps
    /// every server happy.
    static let pieceSize: Int64 = 64 * 1024
    /// Reads in flight at once for one `read` call (512KB).
    static let piecesInFlight = 8

    private let sftp: SFTPClient
    private let files: OpenFiles
    private let onClose: (@Sendable () async -> Void)?

    /// - Parameter onClose: Runs after `close()`, e.g. to close the SSH
    ///   connection if this file system owns it.
    init(sftp: SFTPClient, onClose: (@Sendable () async -> Void)? = nil) {
        self.sftp = sftp
        self.files = OpenFiles(sftp: sftp)
        self.onClose = onClose
    }

    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry] {
        try requireActive()
        let components = try await sftp.listDirectory(atPath: path)
            .flatMap(\.components)
            .filter { $0.filename != "." && $0.filename != ".." }

        // A symlink's own attributes don't say what it points to, so look up
        // the target (stat follows links) to tell folders from files.
        return try await withThrowingTaskGroup(of: RemoteFileEntry.self) { group in
            for component in components {
                let fullPath = Self.join(path, component.filename)
                group.addTask { [sftp] in
                    var attributes = component.attributes
                    if Self.fileType(of: attributes, longname: component.longname) == .symlink,
                       let target = try? await sftp.getAttributes(at: fullPath) {
                        attributes = target
                    }
                    return RemoteFileEntry(
                        name: component.filename,
                        path: fullPath,
                        isDirectory: Self.fileType(of: attributes, longname: component.longname) == .directory,
                        size: attributes.size.map { Int64(clamping: $0) },
                        modificationDate: attributes.accessModificationTime?.modificationTime
                    )
                }
            }
            var entries: [RemoteFileEntry] = []
            for try await entry in group { entries.append(entry) }
            return entries
        }
    }

    func read(_ path: String, range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        try Task.checkCancellation()
        try requireActive()

        let file = try await files.handle(for: path)
        do {
            let data = try await read(file, range: range)
            await files.release(path)
            return data
        } catch {
            await files.release(path)
            throw error
        }
    }

    private func read(_ file: OpenFile, range: Range<Int64>) async throws -> Data {
        let pieces = stride(from: range.lowerBound, to: range.upperBound, by: Int(Self.pieceSize)).map { start in
            start..<min(start + Self.pieceSize, range.upperBound)
        }

        var results: [Int: Data] = [:]
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = 0
            while next < min(Self.piecesInFlight, pieces.count) {
                let index = next, piece = pieces[index]
                group.addTask { (index, try await Self.readPiece(piece, of: file)) }
                next += 1
            }
            while let (index, data) = try await group.next() {
                results[index] = data
                guard next < pieces.count else { continue }
                try Task.checkCancellation()
                let nextIndex = next, piece = pieces[nextIndex]
                group.addTask { (nextIndex, try await Self.readPiece(piece, of: file)) }
                next += 1
            }
        }
        // Citadel can't stop a read that's been sent, so check once they're back.
        try Task.checkCancellation()

        var data = Data(capacity: Int(range.count))
        for index in pieces.indices {
            guard let piece = results[index] else { break }
            data.append(piece)
            if piece.count < pieces[index].count { break } // the file ended here
        }
        return data
    }

    func size(of path: String) async throws -> Int64 {
        try requireActive()
        let attributes = try await sftp.getAttributes(at: path)
        return attributes.size.map { Int64(clamping: $0) } ?? 0
    }

    func createDirectory(at path: String) async throws {
        try requireActive()
        try await sftp.createDirectory(atPath: path)
    }

    func makeParallelConnection() async throws -> any RemoteFileSystem {
        self
    }

    func close() async {
        await files.closeAll()
        await onClose?()
    }

    /// The home folder, where browsing usually starts.
    func homePath() async throws -> String {
        try await sftp.getRealPath(atPath: ".")
    }

    // MARK: - Helpers

    private func requireActive() throws {
        guard sftp.isActive else { throw RemoteFileSystemError.closed }
    }

    /// One piece of a read. A server may return less than asked without having
    /// reached the end, so keep reading until the piece is full or the file ends.
    private static func readPiece(_ piece: Range<Int64>, of file: OpenFile) async throws -> Data {
        var data = Data(capacity: Int(piece.count))
        var offset = piece.lowerBound
        while offset < piece.upperBound {
            let buffer = try await file.value.read(
                from: UInt64(offset),
                length: UInt32(piece.upperBound - offset)
            )
            guard buffer.readableBytes > 0 else { break } // end of file
            data.append(contentsOf: buffer.readableBytesView)
            offset += Int64(buffer.readableBytes)
        }
        return data
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    private enum FileType { case directory, symlink, other }

    private static func fileType(of attributes: SFTPFileAttributes, longname: String) -> FileType {
        if let permissions = attributes.permissions {
            switch permissions & 0o170000 {
            case 0o040000: return .directory
            case 0o120000: return .symlink
            default: return .other
            }
        }
        // No permissions sent: fall back to the `ls -l` style line.
        if longname.hasPrefix("d") { return .directory }
        if longname.hasPrefix("l") { return .symlink }
        return .other
    }
}

/// Citadel's file handle isn't marked Sendable; it only sends requests through
/// the (Sendable) SFTP client, so sharing it between tasks is safe.
private nonisolated struct OpenFile: @unchecked Sendable {
    let value: SFTPFile
}

/// Files kept open for reading, least recently used closed first. A file
/// that's being read is never closed; every `handle(for:)` must be matched by
/// a `release(_:)`.
private actor OpenFiles {
    private static let limit = 16

    private let sftp: SFTPClient
    private var opening: [String: Task<OpenFile, Error>] = [:]
    private var order: [String] = []
    /// Reads in progress per file.
    private var readers: [String: Int] = [:]

    init(sftp: SFTPClient) {
        self.sftp = sftp
    }

    func handle(for path: String) async throws -> OpenFile {
        readers[path, default: 0] += 1
        let task: Task<OpenFile, Error>
        if let existing = opening[path] {
            task = existing
            order.removeAll { $0 == path }
            order.append(path)
        } else {
            let sftp = sftp
            task = Task { OpenFile(value: try await sftp.openFile(filePath: path, flags: .read)) }
            opening[path] = task
            order.append(path)
            evictIfNeeded()
        }

        do {
            return try await task.value
        } catch {
            // Don't keep a failed open around; the next read tries again.
            if opening[path] == task {
                opening[path] = nil
                order.removeAll { $0 == path }
            }
            release(path)
            throw error
        }
    }

    /// Ends a read started with `handle(for:)`.
    func release(_ path: String) {
        guard let count = readers[path] else { return }
        readers[path] = count > 1 ? count - 1 : nil
        evictIfNeeded()
    }

    func closeAll() async {
        let tasks = Array(opening.values)
        opening.removeAll()
        order.removeAll()
        readers.removeAll()
        for task in tasks {
            if let file = try? await task.value { try? await file.value.close() }
        }
    }

    /// Closes the least recently used files beyond the limit, skipping any
    /// being read (so the limit can be passed for a while under heavy use).
    private func evictIfNeeded() {
        var excess = order.count - Self.limit
        var index = 0
        while excess > 0, index < order.count {
            let path = order[index]
            guard readers[path] == nil else {
                index += 1
                continue
            }
            order.remove(at: index)
            excess -= 1
            guard let task = opening.removeValue(forKey: path) else { continue }
            Task { if let file = try? await task.value { try? await file.value.close() } }
        }
    }
}
