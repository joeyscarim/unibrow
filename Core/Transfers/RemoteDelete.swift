import Foundation

/// Deletes files and folders on any `RemoteFileSystem`. Servers have no Trash,
/// so this is for good; the screens that call it ask first.
nonisolated enum RemoteDelete {
    /// Deletes what's at `path` and, for a folder, everything in it, off the
    /// main thread. Stops at the first thing that can't be deleted, leaving
    /// the rest.
    ///
    /// - Parameter deleted: Called with each file or folder once it's gone.
    @concurrent
    static func delete(
        at path: String,
        on fileSystem: any RemoteFileSystem,
        deleted: @Sendable (String) -> Void = { _ in }
    ) async throws {
        let name = RemotePath.name(of: path)
        guard !name.isEmpty else { throw DeleteError.topFolder }
        try await delete([name], in: RemotePath.parent(of: path), on: fileSystem, deleted: deleted)
    }

    /// Deletes the things called `names` in `folder`, each with everything in
    /// it, off the main thread. Stops at the first that can't be deleted. A
    /// name that isn't there (someone else deleted it first) is passed over.
    ///
    /// A link is deleted as a link. What it points at is never followed into,
    /// so deleting a folder that holds a link to somewhere else leaves that
    /// somewhere else alone.
    ///
    /// Whether something is a link comes from the folder's listing, read here
    /// rather than passed in. Asking about one path follows a link and
    /// describes what it points at, and a link to a folder would then be
    /// emptied instead of removed. (An SMB server that shows a link as an
    /// ordinary folder can't be told apart from one: there, as in Finder, the
    /// folder's contents go. One that does show it as a link would delete the
    /// folder it leads to, so that link is refused: see `checkCanChange`.)
    @concurrent
    static func delete(
        _ names: [String],
        in folder: String,
        on fileSystem: any RemoteFileSystem,
        deleted: @Sendable (String) -> Void = { _ in }
    ) async throws {
        try Task.checkCancellation()
        for name in names {
            guard RemotePath.isSafeName(name) else { throw DeleteError.unsafeName(name) }
        }
        let listing = try await fileSystem.contentsOfDirectory(at: folder)
        for name in names {
            // Byte for byte: two names that only look the same ("é" written
            // two ways) are different files on most servers.
            guard let listed = listing.first(where: { $0.name.utf8.elementsEqual(name.utf8) }) else {
                // Already gone, which is what was wanted.
                continue
            }
            try await remove(listed.moved(to: RemotePath.join(folder, name)), on: fileSystem, deleted: deleted)
        }
    }

    private static func remove(
        _ entry: RemoteFileEntry,
        on fileSystem: any RemoteFileSystem,
        deleted: @Sendable (String) -> Void
    ) async throws {
        try Task.checkCancellation()

        guard entry.isDirectory, !entry.isSymbolicLink else {
            // On a share, deleting a link to a folder would delete the folder
            // it leads to and leave the link.
            try await fileSystem.checkCanChange(entry)
            try await fileSystem.removeFile(at: entry.path)
            deleted(entry.path)
            return
        }

        for var child in try await fileSystem.contentsOfDirectory(at: entry.path) {
            // The path is built here from the name alone, so nothing a server
            // says can send a delete outside the folder being deleted.
            guard RemotePath.isSafeName(child.name) else { throw DeleteError.unsafeName(child.name) }
            child = child.moved(to: RemotePath.join(entry.path, child.name))
            try await remove(child, on: fileSystem, deleted: deleted)
        }
        try await fileSystem.removeDirectory(at: entry.path)
        deleted(entry.path)
    }
}

extension RemoteFileEntry {
    /// The same entry at another path.
    nonisolated func moved(to newPath: String) -> RemoteFileEntry {
        RemoteFileEntry(
            name: RemotePath.name(of: newPath),
            path: newPath,
            isDirectory: isDirectory,
            isHidden: isHidden,
            size: size,
            modificationDate: modificationDate,
            creationDate: creationDate,
            isSymbolicLink: isSymbolicLink,
            isSpecial: isSpecial
        )
    }
}

nonisolated enum DeleteError: LocalizedError, Equatable {
    case topFolder
    case unsafeName(String)

    var errorDescription: String? {
        switch self {
        case .topFolder:
            "The top folder of a place can't be deleted."
        case .unsafeName(let name):
            "The server listed something named “\(name)”, which isn't a name a file can have. Nothing more was deleted."
        }
    }
}
