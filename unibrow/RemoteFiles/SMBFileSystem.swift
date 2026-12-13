import AMSMB2
import Foundation

/// A connected SMB share (AMSMB2) as a `RemoteFileSystem`.
///
/// One AMSMB2 connection only has one request in flight at a time, so
/// `makeParallelConnection` opens a separate connection to the same share.
nonisolated final class SMBFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let client: SMB2Manager
    private let serverURL: URL
    private let credential: URLCredential
    private let share: String
    private let encrypted: Bool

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
        guard let client = SMB2Manager(url: serverURL, credential: credential) else {
            throw SMBStoreError.couldNotCreateClient
        }
        try await client.connectShare(name: share, encrypted: encrypted)
        return SMBFileSystem(client: client, serverURL: serverURL, credential: credential, share: share, encrypted: encrypted)
    }

    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry] {
        let results = try await client.contentsOfDirectory(atPath: path)
        return results.compactMap { entry in
            guard let name = entry[.nameKey] as? String,
                  let entryPath = entry[.pathKey] as? String,
                  let resourceType = entry[.fileResourceTypeKey] as? URLFileResourceType
            else {
                return nil
            }
            return RemoteFileEntry(
                name: name,
                path: entryPath,
                isDirectory: resourceType == .directory,
                isHidden: entry[.isHiddenKey] as? Bool ?? false,
                size: entry[.fileSizeKey] as? Int64,
                modificationDate: entry[.contentModificationDateKey] as? Date,
                creationDate: entry[.creationDateKey] as? Date
            )
        }
    }

    func read(_ path: String, range: Range<Int64>) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        try Task.checkCancellation()

        // AMSMB2 can't cancel a read, but it asks its progress handler whether
        // to keep going between pieces, so a cancelled task stops it there.
        let flag = CancellationFlag()
        let data = try await withTaskCancellationHandler {
            try await client.contents(atPath: path, range: range, progress: { _, _ in
                !flag.isCancelled
            })
        } onCancel: {
            flag.cancel()
        }

        // A stopped read returns what it had so far, so don't trust it.
        try Task.checkCancellation()
        return data
    }

    func size(of path: String) async throws -> Int64 {
        let attributes = try await client.attributesOfItem(atPath: path)
        return (attributes[.fileSizeKey] as? Int64) ?? 0
    }

    func createDirectory(at path: String) async throws {
        try await client.createDirectory(atPath: path)
    }

    func makeParallelConnection() async throws -> any RemoteFileSystem {
        try await Self.connect(serverURL: serverURL, credential: credential, share: share, encrypted: encrypted)
    }

    func close() async {
        try? await client.disconnectShare(gracefully: true)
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
