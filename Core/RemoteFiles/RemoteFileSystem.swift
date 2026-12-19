import CoreGraphics
import Foundation

/// What the apps need from a server, whatever protocol it speaks.
///
/// Browsing, thumbnails, the image viewer, both video players and Send To all
/// come down to listing folders and reading byte ranges, so anything that can
/// do those (SMB, SFTP, a folder on this device) works with all of them.
/// Uploads, renames and deletes come down to the few changes at the end, which
/// is what the transfer queue is built on.
nonisolated protocol RemoteFileSystem: AnyObject, Sendable {
    /// A folder's contents, hidden entries included (callers decide what to show).
    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry]

    /// Reads the bytes in `range`. Returns fewer if the file ends first. Stops
    /// and throws `CancellationError` soon after the calling task is cancelled.
    func read(_ path: String, range: Range<Int64>) async throws -> Data

    /// The file's size in bytes.
    func size(of path: String) async throws -> Int64

    /// Makes a new, empty folder at `path`. Its parent must exist.
    func createDirectory(at path: String) async throws

    /// Another connection for work that should run alongside this one, like
    /// thumbnails. Returns `self` when one connection already handles several
    /// requests at once.
    func makeParallelConnection() async throws -> any RemoteFileSystem

    /// Closes the connection. Reads after this fail.
    func close() async

    /// A thumbnail for a file that isn't on this device yet, from whoever
    /// keeps it (iCloud, another app), so showing one doesn't download the
    /// whole file. nil means read the file as usual. Throws when the file isn't
    /// here and there's no thumbnail for it.
    func thumbnailWithoutDownloading(at path: String, maxPixelSize: Int) async throws -> CGImage?

    // MARK: Changing files

    /// What's at `path`, or nil if nothing is. A link is described by what it
    /// points at, so a link to a folder counts as a folder.
    func entry(at path: String) async throws -> RemoteFileEntry?

    /// Starts a new, empty file at `path` to write into. Its folder must
    /// exist. What's already at `path` is removed first; a link there is
    /// removed, never written through to what it points at.
    ///
    /// `existingPath` is the file this one will take the place of once it's
    /// all written, when there is one. Where files have permissions, the new
    /// file has that one's from its first byte, so replacing a file never
    /// lets more people read it, and a script stays one that can be run.
    func openForWriting(_ path: String, replacing existingPath: String?) async throws -> any RemoteFileWriter

    /// Deletes a file. Given a link, deletes the link and never what it
    /// points at. Fails for a folder.
    func removeFile(at path: String) async throws

    /// Deletes a folder, which must be empty.
    func removeDirectory(at path: String) async throws

    /// Renames or moves a file or folder within this file system. Fails if
    /// something is already at `newPath`; callers that want to replace it
    /// remove it first.
    func moveItem(at path: String, to newPath: String) async throws

    /// Sets when the file was last changed, so a copy keeps its date. A date
    /// this kind of server has no way to write down (before 1970, or too far
    /// off) is passed over without an error.
    func setModificationDate(_ date: Date, of path: String) async throws

    /// The name to give something new here that's called `name` where it
    /// comes from. Throws when this place can't hold the name at all, so a
    /// copy can say so before it sends anything.
    ///
    /// A server keeps an accented letter the way it was sent, as one
    /// character or as a letter and a mark, and treats the two as different
    /// names. Names read from a Mac's disk come the second way and nearly
    /// everything else expects the first, so SMB and SFTP hand back that one.
    func nameForNewItem(_ name: String) throws -> String

    /// True where deleting or renaming a link to a folder acts on the folder
    /// it points at rather than on the link, so the caller has to look first.
    var changesGoThroughLinksToFolders: Bool { get }
}

/// A new file being written a piece at a time.
nonisolated protocol RemoteFileWriter: Sendable {
    /// Writes `data` at `offset`. Pieces come in order, each starting where
    /// the last one ended. Stops and throws `CancellationError` soon after the
    /// calling task is cancelled.
    func write(_ data: Data, at offset: Int64) async throws

    /// Finishes the file. Call it once, even if nothing was written (the file
    /// is then empty) or a write failed.
    func close() async throws
}

extension RemoteFileSystem {
    /// Servers have every file at hand: make thumbnails from the file.
    nonisolated func thumbnailWithoutDownloading(at path: String, maxPixelSize: Int) async throws -> CGImage? {
        nil
    }

    /// Starts a new file that doesn't take the place of another.
    nonisolated func openForWriting(_ path: String) async throws -> any RemoteFileWriter {
        try await openForWriting(path, replacing: nil)
    }

    /// A folder on this device takes names as they are.
    nonisolated func nameForNewItem(_ name: String) throws -> String {
        name
    }

    /// Unlinking and renaming act on the link itself nearly everywhere.
    nonisolated var changesGoThroughLinksToFolders: Bool {
        false
    }

    /// Throws if `entry`, as a listing gave it, is a link to a folder on a
    /// server where deleting, renaming or moving it would act on the folder.
    ///
    /// A share lists such a link as a link and nothing more, so this asks
    /// about the path itself, which the server follows.
    nonisolated func checkCanChange(_ entry: RemoteFileEntry) async throws {
        guard changesGoThroughLinksToFolders, entry.isSymbolicLink, !entry.isDirectory else { return }
        if let now = try await self.entry(at: entry.path), now.isDirectory {
            throw LinkError.leadsToFolder(entry.name)
        }
    }

    /// The whole file.
    func readAll(_ path: String) async throws -> Data {
        let size = try await size(of: path)
        return try await read(path, range: 0..<size)
    }
}

/// One file or folder in a listing.
nonisolated struct RemoteFileEntry: Identifiable, Sendable, Hashable {
    let name: String
    /// Full path from the root of the file system, e.g. "/Movies/a.mkv".
    let path: String
    let isDirectory: Bool
    /// Marked hidden by the server, beyond names starting with ".".
    var isHidden = false
    var size: Int64?
    var modificationDate: Date?
    var creationDate: Date?
    /// A link to something else. `isDirectory` and `size` describe what it
    /// points at. Deleting it only ever deletes the link.
    var isSymbolicLink = false
    /// Not a file or a folder: a socket, a device, a pipe. It can't be read,
    /// so copies leave it out.
    var isSpecial = false

    var id: String { path }
}

/// Paths on a `RemoteFileSystem`: "/" between names, "/" for the top.
nonisolated enum RemotePath {
    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// The folder holding `path`. The top's parent is the top.
    static func parent(of path: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return "/" }
        return slash == trimmed.startIndex ? "/" : String(trimmed[..<slash])
    }

    /// The last name in `path`. Empty for the top.
    static func name(of path: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return trimmed }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    /// Whether `path` is `folder` itself or somewhere inside it.
    static func isInside(_ path: String, folder: String) -> Bool {
        if folder == "/" || path == folder { return true }
        return path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Whether a name can be one item in a folder. A name a server sends with
    /// a slash in it, or "..", could otherwise land a file somewhere else.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\u{0}")
    }
}

nonisolated enum LinkError: LocalizedError, Equatable {
    case leadsToFolder(String)

    var errorDescription: String? {
        switch self {
        case .leadsToFolder(let name):
            "“\(name)” is a link to a folder. On a share, deleting, renaming or moving it would change the folder it leads to and leave the link, so Unibrow leaves it alone."
        }
    }
}

nonisolated enum RemoteFileSystemError: LocalizedError {
    /// Closed on purpose, and then used again.
    case closed
    /// Gone without being asked: the server stopped answering or hung up.
    case lost

    var errorDescription: String? {
        switch self {
        case .closed: "The connection to the server was closed."
        case .lost: "The connection to the server was lost."
        }
    }
}

extension Error {
    /// True for errors that mean the connection itself is gone, rather than
    /// something wrong with this one file.
    nonisolated var isConnectionFailure: Bool {
        if self is RemoteFileSystemError { return true }
        guard let posix = self as? POSIXError else { return false }
        // Not EIO: the SMB library uses it for every answer it has no better
        // number for, and a disk uses it for one bad file. A share that has
        // really gone says so as `RemoteFileSystemError.lost`.
        switch posix.code {
        case .ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ETIMEDOUT, .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH,
             .ENETRESET:
            return true
        default:
            return false
        }
    }
}
