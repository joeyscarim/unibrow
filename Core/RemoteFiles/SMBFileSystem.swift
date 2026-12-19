import AMSMB2
import Foundation
import os

/// A connected SMB share (AMSMB2) as a `RemoteFileSystem`.
///
/// One AMSMB2 connection only has one request in flight at a time, so
/// `makeParallelConnection` opens a separate connection to the same share.
///
/// Every request goes through `perform`, which works out what a failure says
/// about the connection and stops using one that's gone.
nonisolated final class SMBFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let client: SMB2Manager
    private let serverURL: URL
    private let credential: URLCredential
    private let share: String
    private let encrypted: Bool
    private let health = OSAllocatedUnfairLock(initialState: Health.good)

    private enum Health {
        case good
        /// The server hung up, or said the share is gone.
        case lost
        /// A request never came back. Nothing more is sent, not even goodbye.
        case abandoned
    }

    /// Connections given up on with a request still out, kept so that they're
    /// never used or closed again.
    ///
    /// When AMSMB2 stops waiting for an answer, it leaves the request with the
    /// C library underneath, pointing at memory that's since been reused. If
    /// the answer turns up while anything else is sent on that connection, and
    /// closing it sends something, the answer is written there: a crash, or
    /// worse. Letting go of the connection closes it too, and waits up to a
    /// minute on whichever thread did the letting go. So it's kept until the
    /// app quits, which costs one socket each time a server stops answering.
    ///
    /// Temporary. AMSMB2 fixed this after 4.0.3 by closing the connection
    /// itself when a wait fails (amosavian/AMSMB2 issue 139, pull request
    /// 140). Once a release has that, this list and `Health.abandoned` can
    /// go, and a timeout can count as an ordinary lost connection.
    private static let abandoned = OSAllocatedUnfairLock(uncheckedState: [SMB2Manager]())

    /// Writing to a connection the server has closed raises a signal that
    /// ends the app unless something has said to ignore it. The C library
    /// doesn't ask for the quiet kind of write, so say it once for the whole
    /// app: the write then fails with an error like any other.
    private static let ignoresBrokenPipes: Void = {
        _ = signal(SIGPIPE, SIG_IGN)
    }()

    private init(client: SMB2Manager, serverURL: URL, credential: URLCredential, share: String, encrypted: Bool) {
        self.client = client
        self.serverURL = serverURL
        self.credential = credential
        self.share = share
        self.encrypted = encrypted
    }

    /// Connects to `share` on the server at `serverURL` (e.g. `smb://nas.local`).
    static func connect(
        serverURL: URL,
        credential: URLCredential,
        share: String,
        encrypted: Bool
    ) async throws -> SMBFileSystem {
        _ = ignoresBrokenPipes
        guard let client = SMB2Manager(url: serverURL, credential: credential) else {
            throw SMBStoreError.couldNotCreateClient
        }
        do {
            try await client.connectShare(name: share, encrypted: encrypted)
        } catch {
            // The error goes on as it is: the screens that connect read it to
            // tell a wrong password from a machine that's off.
            if SMBFailure.kind(of: error) == .stillWaiting {
                abandoned.withLockUnchecked { $0.append(client) }
            }
            throw error
        }
        return SMBFileSystem(client: client, serverURL: serverURL, credential: credential, share: share, encrypted: encrypted)
    }

    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry] {
        let folder = try Self.forServer(path)
        let results = try await perform { try await $0.contentsOfDirectory(atPath: folder) }
        return results.compactMap { entry in
            guard let name = entry[.nameKey] as? String,
                  let resourceType = entry[.fileResourceTypeKey] as? URLFileResourceType
            else {
                return nil
            }
            // A link, or anything else the server marks as needing special
            // handling (a folder joined in from another disk, a file kept in
            // the cloud), is listed as a link whether it leads to a file or a
            // folder, with no size if it really is a link. Copies and deletes
            // look closer before they trust that.
            return RemoteFileEntry(
                name: name,
                path: SMBPath.join(path, name),
                isDirectory: resourceType == .directory,
                isHidden: entry[.isHiddenKey] as? Bool ?? false,
                size: entry[.fileSizeKey] as? Int64,
                modificationDate: FileDates.believable(entry[.contentModificationDateKey] as? Date),
                creationDate: FileDates.believable(entry[.creationDateKey] as? Date),
                isSymbolicLink: resourceType == .symbolicLink
            )
        }
    }

    func read(_ path: String, range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        try Task.checkCancellation()
        let file = try Self.forServer(path)

        // AMSMB2 can't cancel a read, but it asks its progress handler whether
        // to keep going between pieces, so a cancelled task stops it there.
        let flag = CancellationFlag()
        let data = try await withTaskCancellationHandler {
            try await perform {
                try await $0.contents(atPath: file, range: range, progress: { _, _ in
                    !flag.isCancelled
                })
            }
        } onCancel: {
            flag.cancel()
        }

        // A stopped read returns what it had so far, so don't trust it.
        try Task.checkCancellation()
        return data
    }

    func size(of path: String) async throws -> Int64 {
        let file = try Self.forServer(path)
        let attributes = try await perform { try await $0.attributesOfItem(atPath: file) }
        return (attributes[.fileSizeKey] as? Int64) ?? 0
    }

    func createDirectory(at path: String) async throws {
        let folder = try Self.forServer(path, makingSomething: true)
        try await perform { try await $0.createDirectory(atPath: folder) }
    }

    func makeParallelConnection() async throws -> any RemoteFileSystem {
        try await Self.connect(serverURL: serverURL, credential: credential, share: share, encrypted: encrypted)
    }

    // MARK: Changing files

    func entry(at path: String) async throws -> RemoteFileEntry? {
        let item = try Self.forServer(path)
        let attributes: [URLResourceKey: any Sendable]
        do {
            attributes = try await perform { try await $0.attributesOfItem(atPath: item) }
        } catch let error where error.isFileNotFound {
            return nil
        }
        let resourceType = attributes[.fileResourceTypeKey] as? URLFileResourceType
        return RemoteFileEntry(
            name: RemotePath.name(of: path),
            path: path,
            isDirectory: resourceType == .directory,
            size: attributes[.fileSizeKey] as? Int64,
            modificationDate: FileDates.believable(attributes[.contentModificationDateKey] as? Date),
            creationDate: FileDates.believable(attributes[.creationDateKey] as? Date),
            isSymbolicLink: resourceType == .symbolicLink
        )
    }

    func openForWriting(_ path: String, replacing existingPath: String?) async throws -> any RemoteFileWriter {
        // A share decides who can open a new file from the folder it's in,
        // so there's nothing to carry over from the file being replaced.
        let file = try Self.forServer(path, makingSomething: true)

        // The first write makes the file and fails if one is there, so clear
        // out whatever an earlier try left behind.
        do {
            try await perform { try await $0.removeFile(atPath: file) }
        } catch let error where error.isFileNotFound {
            // Nothing to clear.
        }
        return SMBFileWriter(fileSystem: self, path: file)
    }

    /// On a share the same request deletes a file and an empty folder, so
    /// this doesn't fail for a folder the way the others do. Callers look at
    /// what's there first.
    func removeFile(at path: String) async throws {
        let file = try Self.forServer(path)
        try await perform { try await $0.removeFile(atPath: file) }
    }

    func removeDirectory(at path: String) async throws {
        let folder = try Self.forServer(path)
        try await perform { try await $0.removeDirectory(atPath: folder, recursive: false) }
    }

    func moveItem(at path: String, to newPath: String) async throws {
        let from = try Self.forServer(path)
        let to = try Self.forServer(newPath, makingSomething: true)
        try await perform { try await $0.moveItem(atPath: from, toPath: to) }
    }

    func setModificationDate(_ date: Date, of path: String) async throws {
        // AMSMB2 stops the app on a date before 1970, or one too far off to
        // count in seconds.
        guard FileDates.canBeSent(date, upTo: FileDates.lastBelievable) else { return }
        let file = try Self.forServer(path)
        try await perform {
            try await $0.setAttributes(attributes: [.contentModificationDateKey: date], ofItemAtPath: file)
        }
    }

    /// A share keeps a name exactly as sent, and what's sent to one is
    /// composed characters: it's what Finder sends too.
    func nameForNewItem(_ name: String) throws -> String {
        let composed = name.precomposedStringWithCanonicalMapping
        try SMBNames.check(composed)
        return composed
    }

    /// A share follows a link to a folder before it deletes or renames, so
    /// either would land on the folder.
    var changesGoThroughLinksToFolders: Bool { true }

    func close() async {
        // One given up on with a request still out is left alone.
        guard health.withLock({ $0 != .abandoned }) else { return }
        do {
            try await client.disconnectShare(gracefully: true)
        } catch {
            if SMBFailure.kind(of: error) == .stillWaiting { giveUp(.abandoned) }
        }
    }

    // MARK: - The connection

    /// Sends one request. A failure that means the connection has gone comes
    /// out as `RemoteFileSystemError.lost`, and nothing more is sent on it.
    fileprivate func perform<Answer>(_ request: (SMB2Manager) async throws -> Answer) async throws -> Answer {
        guard health.withLock({ $0 == .good }) else { throw RemoteFileSystemError.lost }
        do {
            return try await request(client)
        } catch {
            throw await sortedOut(error)
        }
    }

    /// The error to pass on for a request that failed with `error`.
    private func sortedOut(_ error: any Error) async -> any Error {
        switch SMBFailure.kind(of: error) {
        case .aboutTheItem:
            return error
        case .connectionGone:
            giveUp(.lost)
            return RemoteFileSystemError.lost
        case .stillWaiting:
            giveUp(.abandoned)
            return RemoteFileSystemError.lost
        case .unclear:
            // Ask for the one thing a working connection can't refuse. If
            // that's answered, the error was about the file.
            do {
                try await client.echo()
                return error
            } catch let echoError {
                giveUp(SMBFailure.kind(of: echoError) == .stillWaiting ? .abandoned : .lost)
                return RemoteFileSystemError.lost
            }
        }
    }

    private func giveUp(_ new: Health) {
        let isNewlyAbandoned = health.withLock { current -> Bool in
            // Abandoned is for good.
            guard current != .abandoned else { return false }
            current = new
            return new == .abandoned
        }
        if isNewlyAbandoned {
            let client = client
            Self.abandoned.withLockUnchecked { $0.append(client) }
        }
    }

    /// `path` the way the library takes it, once it's known to mean what it
    /// says. With `makingSomething`, its last name also has to be one a share
    /// can hold.
    private static func forServer(_ path: String, makingSomething: Bool = false) throws -> String {
        try SMBNames.checkSeparators(in: path)
        if makingSomething { try SMBNames.check(RemotePath.name(of: path)) }
        return SMBPath.forServer(path)
    }
}

/// A file being written to an SMB share.
///
/// AMSMB2 has no way to keep a file open between calls, so the first piece
/// makes the file and each later piece reopens it and carries on from where
/// the last one ended. That costs a few round trips a piece, which is why
/// transfers hand over big pieces when the connection is quick.
private nonisolated final class SMBFileWriter: RemoteFileWriter, @unchecked Sendable {
    private let fileSystem: SMBFileSystem
    /// As the library takes it.
    private let path: String
    private let lock = NSLock()
    private var hasCreatedFile = false

    init(fileSystem: SMBFileSystem, path: String) {
        self.fileSystem = fileSystem
        self.path = path
    }

    func write(_ data: Data, at offset: Int64) async throws {
        try Task.checkCancellation()
        let isFirst = lock.withLock { !hasCreatedFile }
        let path = path

        // AMSMB2 can't cancel a write, but it asks its progress handler whether
        // to keep going between pieces, so a cancelled task stops it there.
        let flag = CancellationFlag()
        try await withTaskCancellationHandler {
            try await fileSystem.perform { client in
                if isFirst {
                    try await client.write(data: data, toPath: path, progress: { _ in !flag.isCancelled })
                } else {
                    try await client.append(data: data, toPath: path, offset: offset, progress: { _ in !flag.isCancelled })
                }
            }
        } onCancel: {
            flag.cancel()
        }
        lock.withLock { hasCreatedFile = true }

        // A stopped write returns as if it finished, so don't trust it.
        try Task.checkCancellation()
    }

    func close() async throws {
        // Nothing was written: the file is empty, but it still has to exist.
        if lock.withLock({ !hasCreatedFile }) {
            let path = path
            try await fileSystem.perform { try await $0.write(data: Data(), toPath: path, progress: nil) }
            lock.withLock { hasCreatedFile = true }
        }
    }
}

/// A flag a non-async callback (AMSMB2's progress handler) can check to see if
/// the task that started the read was cancelled.
private nonisolated final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
}
