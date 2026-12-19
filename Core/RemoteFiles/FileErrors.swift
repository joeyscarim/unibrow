import Citadel
import Foundation
import NIOCore

extension Error {
    /// True when the error means there's nothing at that path, whichever file
    /// system it came from.
    nonisolated var isFileNotFound: Bool {
        if let status = self as? SFTPMessage.Status {
            return status.errorCode == .noSuchFile
        }
        if let posix = self as? POSIXError {
            return posix.code == .ENOENT
        }
        if let cocoa = self as? CocoaError {
            return cocoa.code == .fileNoSuchFile || cocoa.code == .fileReadNoSuchFile
        }
        return false
    }

    /// True when the connection is gone (or the work was cancelled), so there's
    /// no point trying the next file. Wider than `isConnectionFailure`, which
    /// the Files tab uses to decide when to reconnect.
    nonisolated var endsTransfer: Bool {
        if self is CancellationError || isConnectionFailure { return true }
        if let copy = self as? CopyError, case .interruptedWhileReplacing = copy { return true }
        if let status = self as? SFTPMessage.Status {
            return status.errorCode == .noConnection || status.errorCode == .connectionLost
        }
        if let sftp = self as? SFTPError {
            switch sftp {
            case .connectionClosed, .missingResponse, .noResponseTarget, .fileHandleInvalid:
                return true
            default:
                return false
            }
        }
        return self is ChannelError || self is IOError
    }
}

/// Turns an error from any of the file systems into a sentence for a person.
nonisolated enum FileErrorMessage {
    static func describe(_ error: Error) -> String {
        if error is CancellationError {
            return "Cancelled."
        }
        if let status = error as? SFTPMessage.Status {
            return describe(status)
        }
        if let sftp = error as? SFTPError {
            switch sftp {
            case .errorStatus(let status):
                return describe(status)
            case .connectionClosed, .missingResponse, .noResponseTarget, .fileHandleInvalid:
                return "The connection to the server was lost."
            default:
                return "The server sent an answer Unibrow didn't understand.\n\n\(String(describing: error))"
            }
        }
        if error is ChannelError || error is IOError {
            return "The connection to the server was lost."
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .ENOENT: return "It isn't there any more."
            case .EACCES, .EPERM: return "You don't have permission to do that."
            case .EEXIST: return "Something with that name is already there."
            case .ENOTEMPTY: return "The folder isn't empty."
            case .ENOSPC, .EDQUOT: return "There isn't enough space left."
            case .EROFS: return "This place can't be changed: it's read-only."
            case .ENAMETOOLONG: return "The name is too long."
            case .EISDIR: return "That's a folder, not a file."
            case .ENOTDIR: return "That's a file, not a folder."
            case .ETXTBSY, .EBUSY: return "It's in use, so the server won't let it be changed. Try again once it's closed."
            case .EDEADLK: return "Part of it is locked by another program."
            case .ENOLINK: return "It's a link, and this kind of server doesn't let Unibrow see what it points at."
            default: break
            }
            if error.isConnectionFailure {
                return "The connection to the server was lost.\n\n\(posix.localizedDescription)"
            }
            return posix.localizedDescription
        }
        if let localized = (error as? LocalizedError)?.errorDescription {
            return localized
        }
        // Cocoa's own messages are already sentences.
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.localizedDescription
        }
        return "Something went wrong.\n\n\(String(describing: error))"
    }

    private static func describe(_ status: SFTPMessage.Status) -> String {
        switch status.errorCode {
        case .noSuchFile:
            return "It isn't there any more."
        case .permissionDenied:
            return "You don't have permission to do that."
        case .noConnection, .connectionLost:
            return "The connection to the server was lost."
        case .unsupportedOperation:
            return "The server doesn't support that."
        default:
            // OpenSSH answers most refusals with just "Failure": a name that's
            // taken, a folder that isn't empty, a full disk.
            let detail = status.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty || detail.caseInsensitiveCompare("Failure") == .orderedSame {
                return "The server refused. The name may be taken, the folder may not be empty, or the disk may be full."
            }
            return "The server refused: \(detail)"
        }
    }
}
