import CoreGraphics
import Foundation
import os

/// Wraps another file system and misbehaves on request, to test what a copy
/// does when a server fails partway.
nonisolated final class FaultyFileSystem: RemoteFileSystem, @unchecked Sendable {
    struct Failure: Error, Equatable {
        let what: String
    }

    struct Faults {
        /// Reads of this path fail once this many bytes have been read from it.
        var failReadOf: String?
        var failReadAfter: Int64 = 0
        /// Every read waits this long first.
        var readDelay: Duration?
        /// Reads return this many bytes fewer than asked, as if the file shrank.
        var shortenReadsBy = 0
        /// Writes fail once this many bytes have been written to one file.
        var failWriteAfter: Int64?
        /// Renames fail.
        var failMove = false
        /// Deleting this path fails.
        var failRemoveOf: String?
        /// Deleting this path works, and then fails as if the answer never came.
        var failRemoveAfterDoingItOf: String?
        /// Listing this folder fails.
        var failListingOf: String?
        /// Making this folder fails.
        var failCreateDirectoryOf: String?
        /// Added to every listing of this folder.
        var extraEntries: [String: [RemoteFileEntry]] = [:]
        /// What's at these paths is listed the way a share lists a link: not a
        /// folder, with nothing in it, whatever it leads to. Asking about the
        /// path itself still says what's really there.
        var listedAsLinks: Set<String> = []
        /// Links the server won't follow: asking about one describes the
        /// link, and reading it fails.
        var linksNotFollowed: Set<String> = []
        /// As on a share: changing a link to a folder changes the folder.
        var changesGoThroughLinksToFolders = false
        /// What `nameForNewItem` does, when it isn't to hand the name back.
        var nameForNewItem: (@Sendable (String) throws -> String)?
        /// An error to use instead of `Failure`, e.g. one that means the connection is gone.
        var error: (any Error)?
    }

    let base: any RemoteFileSystem
    private let faults: OSAllocatedUnfairLock<Faults>
    private let counters = OSAllocatedUnfairLock(initialState: Counters())

    struct Counters {
        var readPaths: [String] = []
        var bytesRead: [String: Int64] = [:]
        var removed: [String] = []
        var writesOpened: [String] = []
    }

    init(_ base: any RemoteFileSystem, faults: Faults = Faults()) {
        self.base = base
        self.faults = OSAllocatedUnfairLock(initialState: faults)
    }

    var log: Counters { counters.withLock { $0 } }

    func change(_ body: @Sendable (inout Faults) -> Void) {
        faults.withLock { body(&$0) }
    }

    private var current: Faults { faults.withLock { $0 } }

    private func failure(_ what: String) -> any Error {
        current.error ?? Failure(what: what)
    }

    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry] {
        let faults = current
        if faults.failListingOf == path { throw failure("list \(path)") }
        let listed = try await base.contentsOfDirectory(at: path).map { entry in
            let path = RemotePath.join(path, entry.name)
            let isLink = faults.listedAsLinks.contains(path) || faults.linksNotFollowed.contains(path)
            return isLink ? Self.link(at: path) : entry
        }
        return listed + (faults.extraEntries[path] ?? [])
    }

    private static func link(at path: String) -> RemoteFileEntry {
        RemoteFileEntry(name: RemotePath.name(of: path), path: path, isDirectory: false, size: 0, isSymbolicLink: true)
    }

    func read(_ path: String, range: Range<Int64>) async throws -> Data {
        let faults = current
        if let delay = faults.readDelay { try await Task.sleep(for: delay) }
        let before = counters.withLock { counters -> Int64 in
            counters.readPaths.append(path)
            return counters.bytesRead[path, default: 0]
        }
        if faults.failReadOf == path, before >= faults.failReadAfter { throw failure("read \(path)") }
        if faults.linksNotFollowed.contains(path) { throw POSIXError(.ENOLINK) }
        let whole = try await base.read(path, range: range)
        let data = faults.shortenReadsBy > 0 ? Data(whole.dropLast(faults.shortenReadsBy)) : whole
        counters.withLock { $0.bytesRead[path, default: 0] += Int64(data.count) }
        return data
    }

    func size(of path: String) async throws -> Int64 {
        try await base.size(of: path)
    }

    func createDirectory(at path: String) async throws {
        if current.failCreateDirectoryOf == path { throw failure("mkdir \(path)") }
        try await base.createDirectory(at: path)
    }

    func makeParallelConnection() async throws -> any RemoteFileSystem { self }

    func close() async {
        await base.close()
    }

    func entry(at path: String) async throws -> RemoteFileEntry? {
        if current.linksNotFollowed.contains(path) { return Self.link(at: path) }
        return try await base.entry(at: path)
    }

    func nameForNewItem(_ name: String) throws -> String {
        try current.nameForNewItem?(name) ?? name
    }

    var changesGoThroughLinksToFolders: Bool { current.changesGoThroughLinksToFolders }

    func openForWriting(_ path: String, replacing existingPath: String?) async throws -> any RemoteFileWriter {
        counters.withLock { $0.writesOpened.append(path) }
        let writer = try await base.openForWriting(path, replacing: existingPath)
        return FaultyWriter(base: writer, failAfter: current.failWriteAfter, error: failure("write \(path)"))
    }

    func removeFile(at path: String) async throws {
        if current.failRemoveOf == path { throw failure("remove \(path)") }
        try await base.removeFile(at: path)
        counters.withLock { $0.removed.append(path) }
        if current.failRemoveAfterDoingItOf == path { throw failure("remove \(path), after removing it") }
    }

    func removeDirectory(at path: String) async throws {
        if current.failRemoveOf == path { throw failure("rmdir \(path)") }
        try await base.removeDirectory(at: path)
        counters.withLock { $0.removed.append(path) }
    }

    func moveItem(at path: String, to newPath: String) async throws {
        if current.failMove { throw failure("move \(path)") }
        try await base.moveItem(at: path, to: newPath)
    }

    func setModificationDate(_ date: Date, of path: String) async throws {
        try await base.setModificationDate(date, of: path)
    }
}

private nonisolated final class FaultyWriter: RemoteFileWriter, @unchecked Sendable {
    private let base: any RemoteFileWriter
    private let failAfter: Int64?
    private let error: any Error
    private let written = OSAllocatedUnfairLock<Int64>(initialState: 0)

    init(base: any RemoteFileWriter, failAfter: Int64?, error: any Error) {
        self.base = base
        self.failAfter = failAfter
        self.error = error
    }

    func write(_ data: Data, at offset: Int64) async throws {
        if let failAfter, written.withLock({ $0 }) >= failAfter { throw error }
        try await base.write(data, at: offset)
        written.withLock { $0 += Int64(data.count) }
    }

    func close() async throws {
        try await base.close()
    }
}
