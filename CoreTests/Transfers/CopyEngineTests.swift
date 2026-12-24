import Foundation
import Testing

/// The copy engine, between two folders on this Mac. Every file system goes
/// through the same engine, so what's checked here holds for SMB and SFTP too;
/// their own write calls are checked against real servers elsewhere.
@Suite nonisolated struct CopyEngineTests {
    let source: TestFolder
    let destination: TestFolder

    init() throws {
        source = try TestFolder("source")
        destination = try TestFolder("destination")
    }

    // MARK: One file

    @Test(arguments: [0, 1, 1_000, 1_048_576, 1_048_577, 3_500_000])
    func copiesAFile(size: Int) async throws {
        let contents = TestFolder.bytes(size)
        let original = try source.write("report.bin", contents)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: original.path)

        let result = try await copy("/report.bin", from: source.fileSystem, to: destination.fileSystem, at: "/report.bin")

        #expect(try destination.data("report.bin") == contents)
        #expect(destination.tree() == ["/report.bin"])
        #expect(result.bytesDone == Int64(size))
        #expect(result.filesDone == 1)
        #expect(result.problemCount == 0)
        let copiedDate = try destination.url("report.bin").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(copiedDate == date)
    }

    @Test func copiesALargeFileAsThePiecesGrow() async throws {
        // Big enough for the piece size to double several times on the way.
        let contents = TestFolder.bytes(48 * 1024 * 1024, seed: 7)
        try source.write("film.mkv", contents)

        try await copy("/film.mkv", from: source.fileSystem, to: destination.fileSystem, at: "/film.mkv")

        #expect(try destination.data("film.mkv") == contents)
        #expect(destination.tree() == ["/film.mkv"])
    }

    @Test func copiesUnderANewName() async throws {
        try source.write("a.txt", "hello")
        try destination.makeFolder("Inbox")

        try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/Inbox/b.txt")

        #expect(try destination.text("Inbox/b.txt") == "hello")
        #expect(destination.tree() == ["/Inbox", "/Inbox/b.txt"])
    }

    @Test func leavesAFileAloneUnlessToldToReplaceIt() async throws {
        try source.write("a.txt", "new")
        try destination.write("a.txt", "old")

        await #expect(throws: CopyError.alreadyExists("a.txt")) {
            try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/a.txt")
        }

        #expect(try destination.text("a.txt") == "old")
        #expect(destination.tree() == ["/a.txt"])
    }

    @Test func replacesAFile() async throws {
        try source.write("a.txt", "new and longer")
        try destination.write("a.txt", "old")

        try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/a.txt", replace: true)

        #expect(try destination.text("a.txt") == "new and longer")
        #expect(destination.tree() == ["/a.txt"])
    }

    @Test func neverReplacesAFolderWithAFile() async throws {
        try source.write("Photos", "a file that happens to be called Photos")
        try destination.write("Photos/keep.jpg", "precious")

        await #expect(throws: CopyError.folderInTheWay("Photos")) {
            try await copy("/Photos", from: source.fileSystem, to: destination.fileSystem, at: "/Photos", replace: true)
        }

        #expect(try destination.text("Photos/keep.jpg") == "precious")
        #expect(destination.tree() == ["/Photos", "/Photos/keep.jpg"])
    }

    @Test func refusesANameThatWouldLandElsewhere() async throws {
        try source.write("a.txt", "x")

        await #expect(throws: CopyError.unsafeName("..")) {
            try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/..")
        }
        #expect(destination.tree().isEmpty)
    }

    // MARK: Failures partway

    @Test func cancellingRemovesTheUnfinishedFile() async throws {
        try source.write("big.bin", TestFolder.bytes(8 * 1024 * 1024))
        try destination.write("big.bin", "the one already here")
        // Slow enough that the rest of the file is seconds away.
        let slow = FaultyFileSystem(source.fileSystem, faults: .init(readDelay: .milliseconds(600)))
        let target = destination.fileSystem
        let progress = TransferProgress()

        let task = Task {
            try await copy("/big.bin", from: slow, to: target, at: "/big.bin", replace: true, progress: progress)
        }
        #expect(await eventually { progress.snapshot.bytesDone > 0 })
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try destination.text("big.bin") == "the one already here")
        #expect(destination.tree() == ["/big.bin"])
    }

    @Test func aReadThatFailsLeavesTheOldFileInPlace() async throws {
        try source.write("big.bin", TestFolder.bytes(6 * 1024 * 1024))
        try destination.write("big.bin", "the one already here")
        let broken = FaultyFileSystem(source.fileSystem, faults: .init(failReadOf: "/big.bin", failReadAfter: 2 * 1024 * 1024))
        let progress = TransferProgress()

        await #expect(throws: FaultyFileSystem.Failure.self) {
            try await copy("/big.bin", from: broken, to: destination.fileSystem, at: "/big.bin", replace: true, progress: progress)
        }

        #expect(try destination.text("big.bin") == "the one already here")
        #expect(destination.tree() == ["/big.bin"])
        // What was sent for the failed file is taken back off the count.
        #expect(progress.snapshot.bytesDone == 0)
        #expect(progress.snapshot.filesDone == 0)
    }

    @Test func aWriteThatFailsLeavesNothingBehind() async throws {
        try source.write("big.bin", TestFolder.bytes(6 * 1024 * 1024))
        let broken = FaultyFileSystem(destination.fileSystem, faults: .init(failWriteAfter: 1024 * 1024))

        await #expect(throws: FaultyFileSystem.Failure.self) {
            try await copy("/big.bin", from: source.fileSystem, to: broken, at: "/big.bin")
        }

        #expect(destination.tree().isEmpty)
    }

    @Test func aFileThatShrinksWhileCopyingIsntPassedOffAsWhole() async throws {
        try source.write("log.txt", TestFolder.bytes(300_000))
        try destination.write("log.txt", "the one already here")
        let shrinking = FaultyFileSystem(source.fileSystem, faults: .init(shortenReadsBy: 10))

        await #expect(throws: CopyError.sourceChanged("log.txt")) {
            try await copy("/log.txt", from: shrinking, to: destination.fileSystem, at: "/log.txt", replace: true)
        }

        #expect(try destination.text("log.txt") == "the one already here")
        #expect(destination.tree() == ["/log.txt"])
    }

    @Test func aRenameThatFailsOnANewFileLeavesNothingBehind() async throws {
        try source.write("a.txt", "new")
        let broken = FaultyFileSystem(destination.fileSystem, faults: .init(failMove: true))

        await #expect(throws: FaultyFileSystem.Failure.self) {
            try await copy("/a.txt", from: source.fileSystem, to: broken, at: "/a.txt")
        }

        #expect(destination.tree().isEmpty)
    }

    @Test func aRenameThatFailsAfterTheOldFileIsGoneKeepsTheNewOne() async throws {
        try source.write("a.txt", "new")
        try destination.write("a.txt", "old")
        let broken = FaultyFileSystem(destination.fileSystem, faults: .init(failMove: true))

        await #expect(throws: CopyError.leftUnderTemporaryName(name: "a.txt", temporaryName: ".a.txt.unibrow-partial")) {
            try await copy("/a.txt", from: source.fileSystem, to: broken, at: "/a.txt", replace: true)
        }

        // Not ideal, but nothing is lost: the new copy is whole and findable.
        #expect(destination.tree() == ["/.a.txt.unibrow-partial"])
        #expect(try destination.text(".a.txt.unibrow-partial") == "new")
    }

    @Test func anOldFileThatCantBeRemovedStaysAndTheNewCopyIsDiscarded() async throws {
        try source.write("a.txt", "new")
        try destination.write("a.txt", "old")
        let broken = FaultyFileSystem(destination.fileSystem, faults: .init(failRemoveOf: "/a.txt"))

        await #expect(throws: FaultyFileSystem.Failure.self) {
            try await copy("/a.txt", from: source.fileSystem, to: broken, at: "/a.txt", replace: true)
        }

        #expect(try destination.text("a.txt") == "old")
        #expect(destination.tree() == ["/a.txt"])
    }

    @Test func losingTheConnectionWhileTheOldFileIsDeletedKeepsTheNewCopy() async throws {
        try source.write("a.txt", "new")
        try destination.write("a.txt", "old")
        // The server does delete the old file. The answer just never arrives.
        let dropped = FaultyFileSystem(destination.fileSystem, faults: .init(
            failRemoveAfterDoingItOf: "/a.txt",
            error: RemoteFileSystemError.lost
        ))

        let expected = CopyError.interruptedWhileReplacing(name: "a.txt", temporaryName: ".a.txt.unibrow-partial")
        await #expect(throws: expected) {
            try await copy("/a.txt", from: source.fileSystem, to: dropped, at: "/a.txt", replace: true)
        }

        // Deleting the new copy as well would have left neither.
        #expect(destination.tree() == ["/.a.txt.unibrow-partial"])
        #expect(try destination.text(".a.txt.unibrow-partial") == "new")
        // It ends a folder copy too, rather than going on to the next file.
        #expect((expected as any Error).endsTransfer)
    }

    @Test func losingTheConnectionBeforeTheOldFileIsDeletedKeepsBoth() async throws {
        try source.write("a.txt", "new")
        try destination.write("a.txt", "old")
        let dropped = FaultyFileSystem(destination.fileSystem, faults: .init(
            failRemoveOf: "/a.txt",
            error: RemoteFileSystemError.lost
        ))

        await #expect(throws: CopyError.self) {
            try await copy("/a.txt", from: source.fileSystem, to: dropped, at: "/a.txt", replace: true)
        }

        #expect(try destination.text("a.txt") == "old")
        #expect(try destination.text(".a.txt.unibrow-partial") == "new")

        // Trying again, with the connection back, finishes the job.
        try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/a.txt", replace: true)
        #expect(destination.tree() == ["/a.txt"])
        #expect(try destination.text("a.txt") == "new")
    }

    @Test func aNameTheOtherEndCantHoldIsRefusedBeforeAnythingIsSent() async throws {
        try source.write("a.txt", "new")
        let picky = FaultyFileSystem(destination.fileSystem, faults: .init(nameForNewItem: { name in
            try SMBNames.check(name)
            return name
        }))

        await #expect(throws: SMBNameError.notAllowed("what?.txt")) {
            try await copy("/a.txt", from: source.fileSystem, to: picky, at: "/what?.txt")
        }

        #expect(picky.log.writesOpened.isEmpty)
        #expect(destination.tree().isEmpty)
    }

    @Test func aLinkTheServerWontFollowIsntCopiedAsAnEmptyFile() async throws {
        try source.write("shortcut.txt", "what the link leads to, which this connection can't reach")
        let share = FaultyFileSystem(source.fileSystem, faults: .init(linksNotFollowed: ["/shortcut.txt"]))

        await #expect(throws: POSIXError.self) {
            try await copy("/shortcut.txt", from: share, to: destination.fileSystem, at: "/shortcut.txt")
        }

        #expect(destination.tree().isEmpty)
    }

    @Test func writesOverWhatAFailedTryLeft() async throws {
        try source.write("a.txt", "fresh")
        try destination.write(".a.txt.unibrow-partial", "junk from a copy that was killed halfway, longer than the real file")

        try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/a.txt")

        #expect(try destination.text("a.txt") == "fresh")
        #expect(destination.tree() == ["/a.txt"])
    }

    /// Private files, shared ones, scripts and read-only ones.
    @Test(arguments: [0o600, 0o640, 0o666, 0o755, 0o444])
    func aReplacedFileKeepsItsPermissions(permissions: Int) async throws {
        try source.write("deploy.sh", "new")
        let old = try destination.write("deploy.sh", "old")
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: old.path)

        try await copy("/deploy.sh", from: source.fileSystem, to: destination.fileSystem, at: "/deploy.sh", replace: true)

        #expect(try destination.text("deploy.sh") == "new")
        #expect(try Self.permissions(of: destination.url("deploy.sh")) == permissions)
    }

    @Test func aReplacedFileDoesntPassOnSetUserID() async throws {
        try source.write("tool", "new")
        let old = try destination.write("tool", "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o4755], ofItemAtPath: old.path)

        try await copy("/tool", from: source.fileSystem, to: destination.fileSystem, at: "/tool", replace: true)

        #expect(try Self.permissions(of: destination.url("tool")) == 0o755)
    }

    @Test func aFileReplacingALinkTakesThePermissionsOfWhatItPointedAt() async throws {
        let outside = try TestFolder("outside")
        let target = try outside.write("secret.env", "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try destination.link("secret.env", to: target.path)
        try source.write("secret.env", "new")

        try await copy("/secret.env", from: source.fileSystem, to: destination.fileSystem, at: "/secret.env", replace: true)

        #expect(try destination.text("secret.env") == "new")
        #expect(try Self.permissions(of: destination.url("secret.env")) == 0o600)
        #expect(try outside.text("secret.env") == "old")
    }

    @Test func aLinkLeftUnderTheTemporaryNameIsntWrittenThrough() async throws {
        let outside = try TestFolder("outside")
        try outside.write("victim.txt", "untouched")
        try destination.link(".a.txt.unibrow-partial", to: outside.url("victim.txt").path)
        try source.write("a.txt", "fresh")

        try await copy("/a.txt", from: source.fileSystem, to: destination.fileSystem, at: "/a.txt")

        #expect(try outside.text("victim.txt") == "untouched")
        #expect(try destination.text("a.txt") == "fresh")
        #expect(destination.tree() == ["/a.txt"])
        // A file of its own now, not the link under a new name.
        let values = try destination.url("a.txt").resourceValues(forKeys: [.isSymbolicLinkKey])
        #expect(values.isSymbolicLink == false)
    }

    private static func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // MARK: Folders

    private func makeAlbum() throws {
        try source.write("Album/cover.jpg", TestFolder.bytes(40_000, seed: 2))
        try source.write("Album/notes.txt", "liner notes")
        try source.write("Album/.hidden", "dot file")
        try source.write("Album/Disc 1/01 Intro.flac", TestFolder.bytes(1_500_000, seed: 3))
        try source.write("Album/Disc 1/02 Übung ñ.flac", TestFolder.bytes(700_000, seed: 4))
        try source.write("Album/Disc 2/Bonus/hidden track.flac", TestFolder.bytes(10, seed: 5))
        try source.makeFolder("Album/Empty")
    }

    private var albumTree: [String] {
        [
            "/Album", "/Album/.hidden", "/Album/Disc 1", "/Album/Disc 1/01 Intro.flac",
            "/Album/Disc 1/02 Übung ñ.flac", "/Album/Disc 2", "/Album/Disc 2/Bonus",
            "/Album/Disc 2/Bonus/hidden track.flac", "/Album/Empty", "/Album/cover.jpg", "/Album/notes.txt",
        ].sorted()
    }

    @Test func copiesAFolderAndEverythingInIt() async throws {
        try makeAlbum()

        let result = try await copy("/Album", from: source.fileSystem, to: destination.fileSystem, at: "/Album")

        // Compared in one Unicode form: disks differ in how they store "Ü".
        let copied: [String] = destination.tree().map(\.precomposedStringWithCanonicalMapping)
        let expected: [String] = albumTree.map(\.precomposedStringWithCanonicalMapping)
        #expect(copied == expected)
        for path in source.tree() {
            let isFolder: Bool = (try? source.url(path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isFolder { continue }
            let original: Data = try source.data(path)
            let arrived: Data = try destination.data(path)
            #expect(arrived == original, "\(path)")
        }
        let totalBytes: Int64 = 2_240_029
        #expect(result.filesTotal == 6)
        #expect(result.filesDone == 6)
        #expect(result.bytesTotal == totalBytes)
        #expect(result.bytesDone == totalBytes)
        #expect(result.problemCount == 0)
        #expect(result.skipped == 0)
    }

    @Test func leavesAFolderAloneUnlessToldToCopyIntoIt() async throws {
        try makeAlbum()
        try destination.write("Album/mine.txt", "already here")

        await #expect(throws: CopyError.alreadyExists("Album")) {
            try await copy("/Album", from: source.fileSystem, to: destination.fileSystem, at: "/Album")
        }

        #expect(destination.tree() == ["/Album", "/Album/mine.txt"])
    }

    @Test func copyingIntoAFolderKeepsWhatElseIsInIt() async throws {
        try makeAlbum()
        try destination.write("Album/mine.txt", "already here")
        try destination.write("Album/notes.txt", "older notes")
        try destination.write("Album/Disc 1/extra.txt", "also already here")

        let result = try await copy("/Album", from: source.fileSystem, to: destination.fileSystem, at: "/Album", replace: true)

        #expect(try destination.text("Album/mine.txt") == "already here")
        #expect(try destination.text("Album/Disc 1/extra.txt") == "also already here")
        #expect(try destination.text("Album/notes.txt") == "liner notes")
        #expect(destination.exists("Album/Disc 2/Bonus/hidden track.flac"))
        #expect(result.problemCount == 0)
        #expect(!destination.tree().contains { $0.hasSuffix(PartialFile.suffix) })
    }

    @Test func neverReplacesAFileWithAFolder() async throws {
        try makeAlbum()
        try destination.write("Album", "a file that happens to be called Album")

        await #expect(throws: CopyError.fileInTheWay("Album")) {
            try await copy("/Album", from: source.fileSystem, to: destination.fileSystem, at: "/Album", replace: true)
        }

        #expect(try destination.text("Album") == "a file that happens to be called Album")
    }

    @Test func leavesOutLinksToFoldersAndThingsThatArentFiles() async throws {
        let elsewhere = try TestFolder("elsewhere")
        try elsewhere.write("secret.txt", "not part of the folder")
        try elsewhere.write("target.txt", "linked file")
        try source.write("Stuff/real.txt", "real")
        try source.link("Stuff/to-folder", to: elsewhere.url.path)
        // Straight back up: following it would never end.
        try source.link("Stuff/loop", to: source.url("Stuff").path)
        try source.link("Stuff/to-file.txt", to: elsewhere.url("target.txt").path)
        try source.link("Stuff/dangling", to: "/nowhere/at/all")
        // Opening a pipe for reading waits for a writer that never comes.
        #expect(mkfifo(source.url("Stuff/pipe").path, 0o644) == 0)

        let result = try await copy("/Stuff", from: source.fileSystem, to: destination.fileSystem, at: "/Stuff")

        #expect(destination.tree() == ["/Stuff", "/Stuff/real.txt", "/Stuff/to-file.txt"])
        // The link's contents were copied; it isn't a link at the other end.
        #expect(try destination.text("Stuff/to-file.txt") == "linked file")
        let values = try destination.url("Stuff/to-file.txt").resourceValues(forKeys: [.isSymbolicLinkKey])
        #expect(values.isSymbolicLink == false)
        #expect(result.skipped == 4)
        #expect(result.problemCount == 0)
        #expect(result.filesTotal == 2)
    }

    /// A share lists a link as "not a folder, nothing in it" whatever it
    /// leads to. Copied as listed, each of these would arrive as an empty
    /// file and count as done.
    @Test func whatAShareListsAsALinkIsLookedAtBeforeItsCopied() async throws {
        try source.write("Share/real.txt", "real")
        try source.write("Share/to-folder/inside.txt", "in the folder the link leads to")
        try source.write("Share/to-file.txt", "what the link leads to")
        try source.write("Share/to-empty.txt", "")
        try source.write("Share/shortcut.txt", "out of reach")
        try source.write("Share/Deeper/shortcut.txt", "out of reach too")
        let share = FaultyFileSystem(source.fileSystem, faults: .init(
            listedAsLinks: ["/Share/to-folder", "/Share/to-file.txt", "/Share/to-empty.txt"],
            linksNotFollowed: ["/Share/shortcut.txt", "/Share/Deeper/shortcut.txt"]
        ))

        let result = try await copy("/Share", from: share, to: destination.fileSystem, at: "/Share")

        // The folder is left out, like any link to a folder. The files come
        // with what's in them. The two that can't be opened are problems.
        #expect(destination.tree() == ["/Share", "/Share/Deeper", "/Share/real.txt", "/Share/to-empty.txt", "/Share/to-file.txt"])
        #expect(try destination.text("Share/to-file.txt") == "what the link leads to")
        #expect(try destination.text("Share/to-empty.txt") == "")
        #expect(result.skipped == 1)
        #expect(Set(result.problems.map(\.path)) == ["/Share/shortcut.txt", "/Share/Deeper/shortcut.txt"])
        #expect(result.filesDone == 3)
        #expect(result.filesTotal == 3)
    }

    @Test func namesAreWrittenTheWayTheOtherEndKeepsThem() async throws {
        // As a Mac's disk hands names over: "é" as "e" and a mark.
        let decomposed = "cafe\u{301}"
        let composed = "caf\u{E9}"
        try source.write("Trip/\(decomposed)/\(decomposed).txt", "au lait")
        try source.write("Trip/what?.txt", "a name a share can't hold")
        try source.write("Trip/why?/inside.txt", "and neither can a folder")
        let share = FaultyFileSystem(destination.fileSystem, faults: .init(nameForNewItem: { name in
            let composed = name.precomposedStringWithCanonicalMapping
            try SMBNames.check(composed)
            return composed
        }))

        let result = try await copy("/Trip", from: source.fileSystem, to: share, at: "/Trip")

        // Byte for byte, which is how a server compares names. Swift's == would
        // call the two forms equal.
        let asked = share.log.writesOpened.map { Array($0.utf8) }
        #expect(asked == [Array("/Trip/\(composed)/.\(composed).txt.unibrow-partial".utf8)])
        #expect(try destination.text("Trip/\(composed)/\(composed).txt") == "au lait")
        // The names it can't hold are said, once each, and nothing is sent for them.
        #expect(Set(result.problems.map(\.path)) == ["/Trip/what?.txt", "/Trip/why?"])
        #expect(result.filesDone == 1)
    }

    @Test func aFileThatCantBeCopiedDoesntStopTheRest() async throws {
        try makeAlbum()
        let flaky = FaultyFileSystem(source.fileSystem, faults: .init(failReadOf: "/Album/Disc 1/01 Intro.flac"))
        let progress = TransferProgress()

        let result = try await copy("/Album", from: flaky, to: destination.fileSystem, at: "/Album", progress: progress)

        #expect(result.problemCount == 1)
        #expect(result.problems.first?.path == "/Album/Disc 1/01 Intro.flac")
        #expect(result.filesDone == 5)
        #expect(!destination.exists("Album/Disc 1/01 Intro.flac"))
        #expect(destination.exists("Album/Disc 2/Bonus/hidden track.flac"))
        #expect(!destination.tree().contains { $0.hasSuffix(PartialFile.suffix) })

        // Trying again copies only what's missing.
        flaky.change { $0.failReadOf = nil }
        let readsBefore = flaky.log.readPaths.count
        progress.startOver()
        let second = try await copy("/Album", from: flaky, to: destination.fileSystem, at: "/Album", progress: progress)

        #expect(Set(flaky.log.readPaths.dropFirst(readsBefore)) == ["/Album/Disc 1/01 Intro.flac"])
        #expect(second.problemCount == 0)
        #expect(second.filesDone == 6)
        #expect(second.bytesDone == second.bytesTotal)
        #expect(try destination.data("Album/Disc 1/01 Intro.flac") == source.data("Album/Disc 1/01 Intro.flac"))
    }

    @Test func aLostConnectionStopsTheFolderRatherThanFailingEveryFile() async throws {
        try makeAlbum()
        let dropped = FaultyFileSystem(source.fileSystem, faults: .init(
            failReadOf: "/Album/cover.jpg",
            error: RemoteFileSystemError.closed
        ))
        let progress = TransferProgress()

        await #expect(throws: RemoteFileSystemError.self) {
            try await copy("/Album", from: dropped, to: destination.fileSystem, at: "/Album", progress: progress)
        }

        #expect(progress.snapshot.problemCount == 0)
        // Nothing after the file it dropped on was tried.
        #expect(!dropped.log.readPaths.contains("/Album/notes.txt"))
    }

    @Test func aFolderThatCantBeReadIsNotedAndTheRestCopied() async throws {
        try makeAlbum()
        let locked = FaultyFileSystem(source.fileSystem, faults: .init(failListingOf: "/Album/Disc 2"))

        let result = try await copy("/Album", from: locked, to: destination.fileSystem, at: "/Album")

        #expect(result.problems.map(\.path) == ["/Album/Disc 2"])
        #expect(result.filesDone == 5)
        #expect(destination.exists("Album/Disc 1/01 Intro.flac"))
        #expect(!destination.exists("Album/Disc 2/Bonus"))
    }

    @Test func aFolderThatCantBeMadeCountsOnceForEverythingInIt() async throws {
        try makeAlbum()
        let full = FaultyFileSystem(destination.fileSystem, faults: .init(failCreateDirectoryOf: "/Album/Disc 2"))

        let result = try await copy("/Album", from: source.fileSystem, to: full, at: "/Album")

        #expect(result.problems.map(\.path) == ["/Album/Disc 2"])
        #expect(!destination.exists("Album/Disc 2"))
        #expect(destination.exists("Album/Disc 1/02 Übung ñ.flac"))
        #expect(destination.exists("Album/notes.txt"))
    }

    @Test func namesAServerShouldntSendAreLeftOut() async throws {
        try source.write("Share/ok.txt", "fine")
        try source.write("escape.txt", "outside the folder being copied")
        let outside = try TestFolder("outside")
        let nested = outside.url("Downloads")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        func named(_ name: String) -> RemoteFileEntry {
            RemoteFileEntry(name: name, path: "/Share/" + name, isDirectory: false, size: 5)
        }
        let hostile = FaultyFileSystem(source.fileSystem, faults: .init(extraEntries: [
            "/Share": [named("../escape.txt"), named(".."), named("a/b.txt"), named("")],
        ]))

        let result = try await copy("/Share", from: hostile, to: LocalFileSystem(rootURL: nested), at: "/Share")

        #expect(result.problemCount == 4)
        #expect(result.filesDone == 1)
        // Only the one real file arrived, and only inside the folder asked for.
        #expect(outside.tree() == ["/Downloads", "/Downloads/Share", "/Downloads/Share/ok.txt"])
    }

    @Test func twoNamesTheDiskCantTellApartArentMergedSilently() async throws {
        try source.write("Mixed/readme.txt", "first")
        let twice = FaultyFileSystem(source.fileSystem, faults: .init(extraEntries: [
            "/Mixed": [RemoteFileEntry(name: "README.TXT", path: "/Mixed/README.TXT", isDirectory: false, size: 5)],
        ]))

        let result = try await copy("/Mixed", from: twice, to: destination.fileSystem, at: "/Mixed")

        #expect(result.problemCount == 1)
        #expect(result.filesDone == 1)
        #expect(!destination.tree().contains { $0.hasSuffix(PartialFile.suffix) })
    }

    @Test func copyingIntoAFolderNeverLetsOneOfTwoSuchNamesReplaceTheOther() async throws {
        try source.write("Mixed/readme.txt", "first")
        try source.write("Mixed/other.txt", "new")
        try destination.write("Mixed/other.txt", "old")
        let twice = FaultyFileSystem(source.fileSystem, faults: .init(extraEntries: [
            "/Mixed": [RemoteFileEntry(name: "README.TXT", path: "/Mixed/README.TXT", isDirectory: false, size: 5)],
        ]))

        let result = try await copy("/Mixed", from: twice, to: destination.fileSystem, at: "/Mixed", replace: true)

        // Replacing is still what happens to a file that was there before.
        #expect(try destination.text("Mixed/other.txt") == "new")
        // But the second of the pair is said, not swapped in for the first.
        #expect(result.problemCount == 1)
        #expect(result.filesDone == 2)
        // Whichever of the pair came first is the one that's there.
        #expect(destination.tree().map { $0.lowercased() } == ["/mixed", "/mixed/other.txt", "/mixed/readme.txt"])
    }

    @Test func leavesOutAnotherTransfersUnfinishedFiles() async throws {
        try source.write("Inbox/done.txt", "done")
        try source.write("Inbox/.movie.mkv.unibrow-partial", "half a file")

        let result = try await copy("/Inbox", from: source.fileSystem, to: destination.fileSystem, at: "/Inbox")

        #expect(destination.tree() == ["/Inbox", "/Inbox/done.txt"])
        #expect(result.filesTotal == 1)
    }

    @Test func aMissingTopFolderFails() async throws {
        try source.makeFolder("Gone")
        let broken = FaultyFileSystem(source.fileSystem, faults: .init(failListingOf: "/Gone"))

        await #expect(throws: FaultyFileSystem.Failure.self) {
            try await copy("/Gone", from: broken, to: destination.fileSystem, at: "/Gone")
        }
        #expect(destination.tree().isEmpty)
    }
}
