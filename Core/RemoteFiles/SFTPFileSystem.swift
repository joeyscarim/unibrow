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
    /// Reads in flight for a transfer, which wants the whole file as fast as
    /// the connection allows (2MB) rather than a quick answer to each seek.
    static let transferPiecesInFlight = 32

    private let sftp: SFTPClient
    private let files: OpenFiles
    private let piecesInFlight: Int
    private let onClose: (@Sendable () async -> Void)?

    /// - Parameters:
    ///   - piecesInFlight: How many reads to keep in flight at once.
    ///   - onClose: Runs after `close()`, e.g. to close the SSH connection if
    ///     this file system owns it.
    init(
        sftp: SFTPClient,
        piecesInFlight: Int = SFTPFileSystem.piecesInFlight,
        onClose: (@Sendable () async -> Void)? = nil
    ) {
        self.sftp = sftp
        self.files = OpenFiles(sftp: sftp)
        self.piecesInFlight = max(1, piecesInFlight)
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
                    let isLink = Self.fileType(of: attributes, longname: component.longname) == .symlink
                    if isLink, let target = try? await sftp.getAttributes(at: fullPath) {
                        attributes = target
                    }
                    let type = Self.fileType(of: attributes, longname: component.longname)
                    return RemoteFileEntry(
                        name: component.filename,
                        path: fullPath,
                        isDirectory: type == .directory,
                        size: attributes.size.map { Int64(clamping: $0) },
                        modificationDate: attributes.accessModificationTime?.modificationTime,
                        isSymbolicLink: isLink,
                        isSpecial: type == .special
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
            while next < min(piecesInFlight, pieces.count) {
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

    // MARK: Changing files

    func entry(at path: String) async throws -> RemoteFileEntry? {
        try requireActive()
        let attributes: SFTPFileAttributes
        do {
            attributes = try await sftp.getAttributes(at: path)
        } catch let error where error.isFileNotFound {
            return nil
        }
        let type = Self.fileType(of: attributes, longname: "")
        return RemoteFileEntry(
            name: RemotePath.name(of: path),
            path: path,
            isDirectory: type == .directory,
            size: attributes.size.map { Int64(clamping: $0) },
            modificationDate: attributes.accessModificationTime?.modificationTime,
            isSpecial: type == .special
        )
    }

    func openForWriting(_ path: String, replacing existingPath: String?) async throws -> any RemoteFileWriter {
        try requireActive()
        await files.forget(path)

        // Who may read, change and run the file being replaced. Only those
        // nine bits: a set-user-ID bit isn't something to hand on.
        var permissions: UInt32?
        if let existingPath, let existing = try? await sftp.getAttributes(at: existingPath).permissions {
            permissions = existing & 0o777
        }

        // The file has to be new. If something is there the open fails rather
        // than writing into it: a link left under this name could point
        // anywhere. Whatever an earlier try left is removed then, and the open
        // tried once more. Usually nothing is, so that's one less round trip
        // for each file in a folder.
        var attributes = SFTPFileAttributes()
        attributes.permissions = permissions
        let create = { [sftp, attributes] in
            try await sftp.openFile(filePath: path, flags: [.write, .create, .forceCreate], attributes: attributes)
        }
        let file: SFTPFile
        do {
            file = try await create()
        } catch {
            try? await sftp.remove(at: path)
            file = try await create()
        }
        return SFTPFileWriter(file: OpenFile(value: file), permissions: permissions)
    }

    func removeFile(at path: String) async throws {
        try requireActive()
        await files.forget(path)
        try await sftp.remove(at: path)
    }

    func removeDirectory(at path: String) async throws {
        try requireActive()
        try await sftp.rmdir(at: path)
    }

    func moveItem(at path: String, to newPath: String) async throws {
        try requireActive()
        // A file kept open for reading would go on showing what was at this
        // name before.
        await files.forget(path)
        await files.forget(newPath)
        try await sftp.rename(at: path, to: newPath)
    }

    func setModificationDate(_ date: Date, of path: String) async throws {
        try requireActive()
        // Citadel stops the app on a date that doesn't fit SFTP's 32 bits.
        guard FileDates.canBeSent(date, upTo: FileDates.lastForSFTP) else { return }
        // SFTP sets both times together; the last read is now.
        let times = SFTPFileAttributes.AccessModificationTime(accessTime: Date(), modificationTime: date)
        try await sftp.setAttributes(at: path, to: SFTPFileAttributes(accessModificationTime: times))
    }

    /// Servers keep a name's bytes as sent. Composed characters are what
    /// everything but a Mac's disk uses.
    func nameForNewItem(_ name: String) throws -> String {
        name.precomposedStringWithCanonicalMapping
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

    /// `special` is a socket, device or pipe. `other` is a plain file, or a
    /// server that didn't say.
    private enum FileType { case directory, symlink, special, other }

    private static func fileType(of attributes: SFTPFileAttributes, longname: String) -> FileType {
        if let permissions = attributes.permissions {
            switch permissions & 0o170000 {
            case 0o040000: return .directory
            case 0o120000: return .symlink
            case 0o010000, 0o020000, 0o060000, 0o140000: return .special
            default: return .other
            }
        }
        // No permissions sent: fall back to the `ls -l` style line.
        switch longname.first {
        case "d": return .directory
        case "l": return .symlink
        case "p", "c", "b", "s": return .special
        default: return .other
        }
    }
}

/// A file being written over SFTP.
///
/// SFTP waits for an answer to every write, and Citadel sends 32KB at a time,
/// so what's handed over is cut into pieces written several at once.
private nonisolated final class SFTPFileWriter: RemoteFileWriter, @unchecked Sendable {
    static let pieceSize = 128 * 1024
    /// Writes in flight at once (1MB, one 32KB write from each piece).
    static let piecesInFlight = 32

    private let file: OpenFile
    /// The permissions the file should end up with, when it takes the place
    /// of one that had some.
    private let permissions: UInt32?

    init(file: OpenFile, permissions: UInt32?) {
        self.file = file
        self.permissions = permissions
    }

    func write(_ data: Data, at offset: Int64) async throws {
        try Task.checkCancellation()
        let starts = Array(stride(from: 0, to: data.count, by: Self.pieceSize))

        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func addNext() {
                let start = starts[next]
                let end = min(start + Self.pieceSize, data.count)
                next += 1
                let piece = ByteBuffer(bytes: data[data.startIndex + start ..< data.startIndex + end])
                group.addTask { [file] in
                    try await file.value.write(piece, at: UInt64(offset) + UInt64(start))
                }
            }
            while next < min(Self.piecesInFlight, starts.count) { addNext() }
            while try await group.next() != nil {
                guard next < starts.count else { continue }
                try Task.checkCancellation()
                addNext()
            }
        }
        // Citadel can't take back a write that's been sent, so check once
        // they've all been answered.
        try Task.checkCancellation()
    }

    func close() async throws {
        // The server may have held some permissions back when it made the
        // file (its umask only ever takes away), so set them exactly now.
        // If it won't, the file keeps the stricter ones it was made with.
        if let permissions {
            var attributes = SFTPFileAttributes()
            attributes.permissions = permissions
            try? await file.value.setAttributes(to: attributes)
        }
        try await file.value.close()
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
    /// Files replaced or removed while being read: closed once the read ends.
    private var outdated: Set<String> = []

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
        if readers[path] == nil, outdated.remove(path) != nil {
            close(path)
        }
        evictIfNeeded()
    }

    /// Closes the file at `path` if it's open and nobody is reading it, so the
    /// next read opens whatever is at that name by then.
    func forget(_ path: String) {
        guard opening[path] != nil else { return }
        if readers[path] == nil {
            close(path)
        } else {
            outdated.insert(path)
        }
    }

    private func close(_ path: String) {
        order.removeAll { $0 == path }
        guard let task = opening.removeValue(forKey: path) else { return }
        Task { if let file = try? await task.value { try? await file.value.close() } }
    }

    func closeAll() async {
        let tasks = Array(opening.values)
        opening.removeAll()
        order.removeAll()
        readers.removeAll()
        outdated.removeAll()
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
