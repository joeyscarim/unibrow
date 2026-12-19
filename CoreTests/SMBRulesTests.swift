import Foundation
import Testing

/// The rules `SMBFileSystem` goes by. The file system itself needs a real
/// share to run against, so what can be checked without one is kept apart
/// from it and checked here.
@Suite nonisolated struct SMBRulesTests {
    // MARK: What a failure says about the connection

    @Test func aServersAnswerAboutOneFileIsntTakenForALostConnection() {
        let aboutTheItem: [POSIXErrorCode] = [
            .ENOENT, .EACCES, .EEXIST, .ENOTEMPTY, .ENOSPC, .EISDIR, .ENOTDIR, .EROFS, .ETXTBSY, .EDEADLK, .ENOLINK,
            .EINVAL, .EBADF, .EXDEV,
        ]
        for code in aboutTheItem {
            #expect(SMBFailure.kind(of: code) == .aboutTheItem, "\(code)")
        }
    }

    @Test func noAnswerInTimeMeansTheConnectionCantBeUsedAgain() {
        #expect(SMBFailure.kind(of: .ETIMEDOUT) == .stillWaiting)
        #expect(SMBFailure.kind(of: .EINTR) == .stillWaiting)
    }

    @Test func aServerThatHungUpIsALostConnection() {
        for code in [POSIXErrorCode.ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ENETRESET, .EHOSTUNREACH] {
            #expect(SMBFailure.kind(of: code) == .connectionGone, "\(code)")
        }
    }

    /// The library reports a dropped connection as "not permitted", and any
    /// answer it has no number for as an I/O error.
    @Test func theNumbersTheLibraryUsesForTwoThingsHaveToBeChecked() {
        for code in [POSIXErrorCode.EPERM, .EIO, .ECANCELED, .ENODATA] {
            #expect(SMBFailure.kind(of: code) == .unclear, "\(code)")
        }
    }

    @Test func onlyTheLibrarysOwnErrorsAreSorted() {
        #expect(SMBFailure.kind(of: CancellationError()) == .aboutTheItem)
        #expect(SMBFailure.kind(of: SMBNameError.notAllowed("a:b")) == .aboutTheItem)
        #expect(SMBFailure.kind(of: POSIXError(.ETIMEDOUT)) == .stillWaiting)
    }

    @Test func anIOErrorAloneDoesntEndATransfer() {
        // One file a server can't read shouldn't stop the folder it's in.
        #expect(!(POSIXError(.EIO) as any Error).endsTransfer)
        #expect(!(POSIXError(.EPERM) as any Error).endsTransfer)
        #expect((RemoteFileSystemError.lost as any Error).endsTransfer)
        #expect((RemoteFileSystemError.lost as any Error).isConnectionFailure)
        #expect((POSIXError(.ENETRESET) as any Error).isConnectionFailure)
    }

    // MARK: Names

    @Test func aShareCantHoldTheseNames() {
        for name in ["a\\b", "..\\..\\x", "a:b", "what?.txt", "star*", "say \"hi\"", "a<b", "a>b", "a|b", "tab\there", "line\nbreak"] {
            #expect(!SMBNames.isAllowed(name), "\(name)")
            #expect(throws: SMBNameError.notAllowed(name)) { try SMBNames.check(name) }
        }
    }

    @Test func aShareCanHoldTheseNames() throws {
        for name in ["photo.jpg", ".hidden", "_DSC0001.JPG", "caf\u{E9}", "한글.txt", "a b", "100% (final) [2].txt", "it's", "a;b", "a,b", "~tmp", "#1", "$x", "a&b", "a+b=c", "{x}", "!"] {
            #expect(SMBNames.isAllowed(name), "\(name)")
            try SMBNames.check(name)
        }
    }

    /// A backslash is what a share puts between folders, so a name with one
    /// in it means somewhere else by the time the server reads it.
    @Test func aPathThatWouldMeanSomewhereElseIsRefused() throws {
        try SMBNames.checkSeparators(in: "/Photos/2024/a.jpg")
        try SMBNames.checkSeparators(in: "/")
        #expect(throws: SMBNameError.notAllowed("..\\..\\Windows")) {
            try SMBNames.checkSeparators(in: "/Inbox/..\\..\\Windows/x.txt")
        }
        #expect(throws: SMBNameError.notAllowed("a\\b")) {
            try SMBNames.checkSeparators(in: "/Inbox/a\\b")
        }
    }

    @Test func saysWhatsWrongWithAName() {
        let message = SMBNameError.notAllowed("notes 12:30").errorDescription ?? ""
        #expect(message.contains("notes 12:30"))
        // On a Mac that file shows as "notes 12/30".
        #expect(message.contains("Finder"))
        #expect(SMBNameError.notAllowed("what?").errorDescription?.contains("Finder") == false)
    }

    // MARK: Paths

    @Test func aListedPathIsTheNameExactlyAsTheServerSentIt() {
        // One character on the server. Built through a file URL, which is how
        // the library does it, it comes back as two, and a server that keeps
        // the forms apart has no file by that name.
        let composed = "caf\u{E9}.txt"
        let decomposed = "cafe\u{301}.txt"

        #expect(Array(SMBPath.join("/Menus", composed).utf8) == Array("/Menus/caf\u{E9}.txt".utf8))
        #expect(Array(SMBPath.join("/Menus", decomposed).utf8) == Array("/Menus/cafe\u{301}.txt".utf8))
        #expect(Array(SMBPath.join("/", composed).utf8) == Array("/caf\u{E9}.txt".utf8))
    }

    @Test func aListedPathAlwaysStartsAtTheTop() {
        #expect(SMBPath.join("", "a.txt") == "/a.txt")
        #expect(SMBPath.join("/", "a.txt") == "/a.txt")
        #expect(SMBPath.join("Movies", "a.mkv") == "/Movies/a.mkv")
        #expect(SMBPath.join("/Movies/", "a.mkv") == "/Movies/a.mkv")
    }

    @Test func pathsGoToTheLibraryWithoutASlashAtEitherEnd() {
        #expect(SMBPath.forServer("/") == "")
        #expect(SMBPath.forServer("/Movies") == "Movies")
        #expect(SMBPath.forServer("/Movies/a.mkv") == "Movies/a.mkv")
        #expect(SMBPath.forServer("/Movies/") == "Movies")
        #expect(SMBPath.forServer("Movies/a b/c.txt") == "Movies/a b/c.txt")
    }

    // MARK: Dates

    @Test func onlyDatesAServerHasRoomForAreSent() {
        let year1960 = Date(timeIntervalSince1970: -315_619_200)
        let year2024 = Date(timeIntervalSince1970: 1_700_000_000)
        let year2200 = Date(timeIntervalSince1970: 7_258_118_400)

        #expect(FileDates.canBeSent(year2024, upTo: FileDates.lastForSFTP))
        #expect(FileDates.canBeSent(Date(timeIntervalSince1970: 0), upTo: FileDates.lastForSFTP))
        // Each of these used to stop the app.
        #expect(!FileDates.canBeSent(year1960, upTo: FileDates.lastForSFTP))
        #expect(!FileDates.canBeSent(year2200, upTo: FileDates.lastForSFTP))
        #expect(!FileDates.canBeSent(year1960, upTo: FileDates.lastBelievable))
        #expect(!FileDates.canBeSent(Date(timeIntervalSince1970: .infinity), upTo: FileDates.lastBelievable))
        #expect(!FileDates.canBeSent(Date(timeIntervalSince1970: .nan), upTo: FileDates.lastBelievable))
        // A share has room for more than SFTP does.
        #expect(FileDates.canBeSent(year2200, upTo: FileDates.lastBelievable))
    }

    @Test func aDateThatCantBeRightIsntShown() {
        let real = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(FileDates.believable(real) == real)
        #expect(FileDates.believable(nil) == nil)
        // What the library makes of a file with no date: the year 60056.
        #expect(FileDates.believable(Date(timeIntervalSince1970: 1_833_029_933_770)) == nil)
    }
}
