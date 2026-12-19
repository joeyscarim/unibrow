import Foundation

/// What a failed request says about the SMB connection it was sent on.
///
/// AMSMB2 reports everything as a POSIX error, and the number alone doesn't
/// say whether the server answered about one file or stopped answering at
/// all. `SMBFileSystem` uses this to decide whether to carry on.
nonisolated enum SMBFailure {
    enum Kind: Equatable {
        /// The server answered, and the answer is about this file or folder.
        case aboutTheItem
        /// The server said the connection or the share is gone, or there was
        /// nothing left to send on.
        case connectionGone
        /// No answer came in time, so the request is still out. The library
        /// can't be used on this connection again: see `SMBFileSystem`.
        case stillWaiting
        /// Could be either. The library uses these numbers for a dropped
        /// connection (EPERM, of all things) and for answers it has no better
        /// number for (EIO), so the only way to tell is to ask the server
        /// something else.
        case unclear
    }

    static func kind(of code: POSIXErrorCode) -> Kind {
        switch code {
        case .ETIMEDOUT, .EINTR:
            .stillWaiting
        case .ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH, .EHOSTDOWN,
             .ENETRESET, .ESHUTDOWN:
            .connectionGone
        case .EPERM, .EIO, .ECANCELED, .ENODATA, .EAGAIN:
            .unclear
        default:
            .aboutTheItem
        }
    }

    static func kind(of error: any Error) -> Kind {
        guard let posix = error as? POSIXError else { return .aboutTheItem }
        return kind(of: posix.code)
    }
}

/// The names a share can hold.
nonisolated enum SMBNames {
    /// Never allowed in a name on a share, whatever the server runs on: these
    /// are the protocol's rules, which come from Windows.
    static let forbidden: Set<Character> = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]

    /// Whether something new on a share can be called `name`.
    ///
    /// The backslash is the one that matters most. It's what a share puts
    /// between folders, so a file called `..\..\x`, which a Mac or a Linux
    /// machine is happy to hold, would be written two folders up from where
    /// it was sent. A colon is nearly as bad: on Windows `a:b` means a hidden
    /// part named b of a file named a.
    static func isAllowed(_ name: String) -> Bool {
        !name.contains(where: forbidden.contains) && !name.unicodeScalars.contains { $0.value < 0x20 }
    }

    /// Throws unless something new on a share can be called `name`.
    static func check(_ name: String) throws {
        guard isAllowed(name) else { throw SMBNameError.notAllowed(name) }
    }

    /// Throws if `path` would mean somewhere other than it says once the
    /// server reads it. Checked for every request, not only the ones that
    /// make something.
    static func checkSeparators(in path: String) throws {
        guard path.contains("\\") else { return }
        let name = path.split(separator: "/").first { $0.contains("\\") }.map(String.init) ?? path
        throw SMBNameError.notAllowed(name)
    }
}

/// Paths on a share.
nonisolated enum SMBPath {
    /// Where `name` is in `folder`, starting with a slash.
    ///
    /// Built from the name exactly as the server sent it. AMSMB2 offers a
    /// path of its own, but makes it with a file URL, which rewrites accented
    /// letters the way a Mac's disk stores them ("é" as "e" and a mark). A
    /// server that keeps the two apart then has no file by that name.
    static func join(_ folder: String, _ name: String) -> String {
        let joined = RemotePath.join(folder, name)
        return joined.hasPrefix("/") ? joined : "/" + joined
    }

    /// `path` the way the library wants it: no slash at either end. Most of
    /// its calls trim them anyway, but the ones for links don't, and a path
    /// that starts with a separator is one Windows turns down.
    static func forServer(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

nonisolated enum SMBNameError: LocalizedError, Equatable {
    case notAllowed(String)

    var errorDescription: String? {
        switch self {
        case .notAllowed(let name):
            let rule = "“\(name)” can't be used on a share. A name there can't contain \\ / : * ? \" < > or |."
            // Finder swaps the two, so the name on screen has a slash in it.
            return name.contains(":") ? rule + " (Finder shows a colon as a slash.)" : rule
        }
    }
}
