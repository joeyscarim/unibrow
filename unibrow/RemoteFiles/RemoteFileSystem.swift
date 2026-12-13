import Foundation

/// What the Files tab needs from a server, whatever protocol it speaks.
///
/// Browsing, thumbnails, the image viewer, both video players and Send To all
/// come down to listing folders and reading byte ranges, so anything that can
/// do those (SMB, SFTP) works with all of them. The one change it can make is
/// a new folder.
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
}

extension RemoteFileSystem {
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

    var id: String { path }
}

nonisolated enum RemoteFileSystemError: LocalizedError {
    case closed

    var errorDescription: String? {
        switch self {
        case .closed: "The connection to the server was closed."
        }
    }
}

extension Error {
    /// True for errors that mean the connection itself is gone, rather than
    /// something wrong with this one file.
    nonisolated var isConnectionFailure: Bool {
        if self is RemoteFileSystemError { return true }
        guard let posix = self as? POSIXError else { return false }
        switch posix.code {
        case .ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ETIMEDOUT, .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH, .EIO:
            return true
        default:
            return false
        }
    }
}
