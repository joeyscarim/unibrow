import Citadel
import Foundation
import Testing

/// The SFTP file system and the copy engine against a real OpenSSH server
/// (see `LoopbackSSHServer`). Off unless `UNIBROW_SFTP_SERVER_TESTS=1`;
/// `make test-servers` sets it.
@Suite(.enabled(if: LoopbackSSHServer.isEnabled), .serialized)
nonisolated struct SFTPServerTests {
    let server: LoopbackSSHServer
    let local: TestFolder

    init() throws {
        server = try LoopbackSSHServer()
        local = try TestFolder("local")
    }

    // MARK: Copying

    @Test(arguments: [0, 1, 32_768, 131_073, 5_000_000])
    func uploadsAFile(size: Int) async throws {
        let contents = TestFolder.bytes(size)
        try local.write("photo.jpg", contents)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.url("photo.jpg").path)
        let sftp = try await server.connect()

        try await copy("/photo.jpg", from: local.fileSystem, to: sftp, at: server.path("photo.jpg"))
        await sftp.close()

        #expect(try server.data("photo.jpg") == contents)
        // Nothing left under a temporary name.
        #expect(server.tree() == ["/photo.jpg"])
        // The copy keeps the file's date.
        let attributes = try FileManager.default.attributesOfItem(atPath: server.url("photo.jpg").path)
        #expect(attributes[.modificationDate] as? Date == date)
    }

    /// SFTP counts seconds from 1970 in 32 bits. A date outside that used to
    /// stop the app when the copy tried to pass it on.
    @Test(arguments: [-315_619_200.0, -1.0, 7_258_118_400.0])
    func aFileDatedOutsideWhatSFTPCanSayStillUploads(secondsSince1970: Double) async throws {
        try local.write("old photo.jpg", "scanned")
        let date = Date(timeIntervalSince1970: secondsSince1970)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.url("old photo.jpg").path)
        let started = Date()
        let sftp = try await server.connect()

        try await copy("/old photo.jpg", from: local.fileSystem, to: sftp, at: server.path("old photo.jpg"))
        await sftp.close()

        #expect(try server.text("old photo.jpg") == "scanned")
        // It can't keep that date, so it has the date it arrived.
        let attributes = try FileManager.default.attributesOfItem(atPath: server.url("old photo.jpg").path)
        let arrived = try #require(attributes[.modificationDate] as? Date)
        #expect(abs(arrived.timeIntervalSince(started)) < 120)
    }

    /// A Mac's disk hands over "é" as "e" and a mark. A server keeps the
    /// bytes it's sent, and everything else expects one character.
    @Test func uploadedNamesUseComposedCharacters() async throws {
        let decomposed = "cafe\u{301}"
        let composed = "caf\u{E9}"
        try local.write("Menus/\(decomposed).txt", "au lait")
        let sftp = try await server.connect()

        try await copy("/Menus", from: local.fileSystem, to: sftp, at: server.path("Menus"))
        let listed = try await sftp.contentsOfDirectory(at: server.path("Menus"))
        // An upload that names an existing file exactly, however it's
        // written, still goes to that file.
        try local.write("again.txt", "noir")
        let exact = server.path("Menus/\(decomposed).txt")
        try await copy("/again.txt", from: local.fileSystem, to: sftp, at: exact, replace: true)
        await sftp.close()

        // Byte for byte: Swift's == would call the two forms equal.
        #expect(listed.map { Array($0.name.utf8) } == [Array("\(composed).txt".utf8)])
        #expect(try server.text("Menus/\(composed).txt") == "noir")
    }

    @Test(arguments: [0, 1, 65_536, 65_537, 5_000_000])
    func downloadsAFile(size: Int) async throws {
        let contents = TestFolder.bytes(size)
        try server.write("movie.mkv", contents)
        let sftp = try await server.connect()

        try await copy(server.path("movie.mkv"), from: sftp, to: local.fileSystem, at: "/movie.mkv")
        await sftp.close()

        #expect(try local.data("movie.mkv") == contents)
        #expect(local.tree() == ["/movie.mkv"])
    }

    @Test func leavesAFileAloneUnlessToldToReplaceIt() async throws {
        try local.write("notes.txt", "new")
        try server.write("notes.txt", "old")
        let sftp = try await server.connect()

        await #expect(throws: CopyError.alreadyExists("notes.txt")) {
            try await copy("/notes.txt", from: local.fileSystem, to: sftp, at: server.path("notes.txt"))
        }
        #expect(try server.text("notes.txt") == "old")

        try await copy("/notes.txt", from: local.fileSystem, to: sftp, at: server.path("notes.txt"), replace: true)
        await sftp.close()

        #expect(try server.text("notes.txt") == "new")
        #expect(server.tree() == ["/notes.txt"])
    }

    @Test func copiesAFolderUpAndBackDown() async throws {
        let photo = TestFolder.bytes(300_000)
        let other = TestFolder.bytes(70_001)
        try local.write("Album/a.jpg", photo)
        try local.write("Album/Trip to Zürich/b file.jpg", other)
        try local.write("Album/Trip to Zürich/empty.txt", Data())
        try local.write("Album/.hidden", "h")
        try local.makeFolder("Album/Empty Folder")
        let sftp = try await server.connect()

        let up = try await copy("/Album", from: local.fileSystem, to: sftp, at: server.path("Album"))
        #expect(up.filesDone == 4)
        #expect(up.problemCount == 0)
        #expect(server.tree() == local.tree())

        let back = try TestFolder("back")
        let down = try await copy(server.path("Album"), from: sftp, to: back.fileSystem, at: "/Album")
        await sftp.close()

        #expect(down.filesDone == 4)
        #expect(down.problemCount == 0)
        #expect(back.tree() == local.tree())
        #expect(try back.data("Album/a.jpg") == photo)
        #expect(try back.data("Album/Trip to Zürich/b file.jpg") == other)
        #expect(try back.data("Album/Trip to Zürich/empty.txt").isEmpty)
        #expect(try back.text("Album/.hidden") == "h")
    }

    @Test func copyingIntoAFolderKeepsWhatElseIsInIt() async throws {
        try local.write("Album/a.jpg", "new a")
        try local.write("Album/c.jpg", "c")
        try server.write("Album/a.jpg", "old a")
        try server.write("Album/b.jpg", "b")
        let sftp = try await server.connect()

        await #expect(throws: CopyError.alreadyExists("Album")) {
            try await copy("/Album", from: local.fileSystem, to: sftp, at: server.path("Album"))
        }
        #expect(try server.text("Album/a.jpg") == "old a")

        try await copy("/Album", from: local.fileSystem, to: sftp, at: server.path("Album"), replace: true)
        await sftp.close()

        #expect(server.tree() == ["/Album", "/Album/a.jpg", "/Album/b.jpg", "/Album/c.jpg"])
        #expect(try server.text("Album/a.jpg") == "new a")
        #expect(try server.text("Album/b.jpg") == "b")
    }

    @Test func cancellingAnUploadLeavesNothingBehind() async throws {
        try local.write("big.bin", TestFolder.bytes(40_000_000))
        let sftp = try await server.connect()
        let slow = FaultyFileSystem(local.fileSystem, faults: .init(readDelay: .milliseconds(250)))
        let progress = TransferProgress()

        let copying = Task {
            try await copy("/big.bin", from: slow, to: sftp, at: server.path("big.bin"), progress: progress)
        }
        #expect(await eventually { progress.snapshot.bytesDone >= 1_000_000 })
        copying.cancel()
        await #expect(throws: CancellationError.self) { try await copying.value }
        await sftp.close()

        #expect(server.tree() == [])
    }

    @Test func cancellingAReplacementLeavesTheOldFile() async throws {
        try server.write("big.bin", "the old one")
        try local.write("big.bin", TestFolder.bytes(40_000_000))
        let sftp = try await server.connect()
        let slow = FaultyFileSystem(local.fileSystem, faults: .init(readDelay: .milliseconds(250)))
        let progress = TransferProgress()

        let copying = Task {
            try await copy("/big.bin", from: slow, to: sftp, at: server.path("big.bin"), replace: true, progress: progress)
        }
        #expect(await eventually { progress.snapshot.bytesDone >= 1_000_000 })
        copying.cancel()
        await #expect(throws: CancellationError.self) { try await copying.value }
        await sftp.close()

        #expect(server.tree() == ["/big.bin"])
        #expect(try server.text("big.bin") == "the old one")
    }

    /// Private files, shared ones (which the server's umask would narrow),
    /// scripts and read-only ones.
    @Test(arguments: [0o600, 0o640, 0o666, 0o755, 0o444])
    func aReplacedFileKeepsItsPermissions(permissions: Int) async throws {
        let old = try server.write("deploy.sh", "old")
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: old.path)
        try local.write("deploy.sh", TestFolder.bytes(200_000))
        let sftp = try await server.connect()

        try await copy("/deploy.sh", from: local.fileSystem, to: sftp, at: server.path("deploy.sh"), replace: true)
        await sftp.close()

        #expect(try server.data("deploy.sh") == local.data("deploy.sh"))
        #expect(server.tree() == ["/deploy.sh"])
        let attributes = try FileManager.default.attributesOfItem(atPath: server.url("deploy.sh").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == permissions)
    }

    @Test func aPrivateFileIsNeverOpenToOthersWhileItsReplacementArrives() async throws {
        let old = try server.write("secret.env", "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: old.path)
        try local.write("secret.env", TestFolder.bytes(20_000_000))
        let sftp = try await server.connect()
        let slow = FaultyFileSystem(local.fileSystem, faults: .init(readDelay: .milliseconds(300)))
        let progress = TransferProgress()
        let partial = server.url(".secret.env.unibrow-partial")

        let copying = Task {
            try await copy("/secret.env", from: slow, to: sftp, at: server.path("secret.env"), replace: true, progress: progress)
        }
        #expect(await eventually { progress.snapshot.bytesDone >= 1_000_000 })
        // Part-way through: the unfinished file is already as private as the one it replaces.
        let attributes = try FileManager.default.attributesOfItem(atPath: partial.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        _ = try await copying.value
        await sftp.close()

        #expect(server.tree() == ["/secret.env"])
    }

    @Test func aLinkLeftUnderTheTemporaryNameIsntWrittenThrough() async throws {
        let outside = try TestFolder("outside")
        try outside.write("victim.txt", "untouched")
        try FileManager.default.createSymbolicLink(
            atPath: server.url(".a.txt.unibrow-partial").path, withDestinationPath: outside.url("victim.txt").path
        )
        try local.write("a.txt", "fresh")
        let sftp = try await server.connect()

        try await copy("/a.txt", from: local.fileSystem, to: sftp, at: server.path("a.txt"))
        await sftp.close()

        #expect(try outside.text("victim.txt") == "untouched")
        #expect(try server.text("a.txt") == "fresh")
        #expect(server.tree() == ["/a.txt"])
        let values = try server.url("a.txt").resourceValues(forKeys: [.isSymbolicLinkKey])
        #expect(values.isSymbolicLink == false)
    }

    @Test func aFileReadBeforeItWasReplacedReadsNewAfterwards() async throws {
        try server.write("config.txt", "old contents")
        try local.write("config.txt", "new")
        let sftp = try await server.connect()

        #expect(try await sftp.readAll(server.path("config.txt")) == Data("old contents".utf8))
        try await copy("/config.txt", from: local.fileSystem, to: sftp, at: server.path("config.txt"), replace: true)
        #expect(try await sftp.readAll(server.path("config.txt")) == Data("new".utf8))
        await sftp.close()
    }

    // MARK: Listing

    @Test func tellsFilesFoldersLinksAndPipesApart() async throws {
        try server.write("file.txt", "x")
        try server.makeFolder("Folder")
        try FileManager.default.createSymbolicLink(atPath: server.url("link-to-file").path, withDestinationPath: "file.txt")
        try FileManager.default.createSymbolicLink(atPath: server.url("link-to-folder").path, withDestinationPath: "Folder")
        try FileManager.default.createSymbolicLink(atPath: server.url("link-to-nothing").path, withDestinationPath: "missing")
        #expect(mkfifo(server.url("pipe").path, 0o600) == 0)
        let sftp = try await server.connect()

        let listing = try await sftp.contentsOfDirectory(at: server.path())
        let byName = Dictionary(uniqueKeysWithValues: listing.map { ($0.name, $0) })
        let file = try await sftp.entry(at: server.path("file.txt"))
        let folder = try await sftp.entry(at: server.path("Folder"))
        let missing = try await sftp.entry(at: server.path("nothing-here"))
        await sftp.close()

        #expect(byName.keys.sorted() == ["Folder", "file.txt", "link-to-file", "link-to-folder", "link-to-nothing", "pipe"])
        #expect(byName["file.txt"]?.isDirectory == false)
        #expect(byName["file.txt"]?.size == 1)
        #expect(byName["file.txt"]?.path == server.path("file.txt"))
        #expect(byName["Folder"]?.isDirectory == true)
        #expect(byName["Folder"]?.isSymbolicLink == false)
        #expect(byName["link-to-file"]?.isSymbolicLink == true)
        #expect(byName["link-to-file"]?.isDirectory == false)
        #expect(byName["link-to-folder"]?.isSymbolicLink == true)
        #expect(byName["link-to-folder"]?.isDirectory == true)
        #expect(byName["link-to-nothing"]?.isSymbolicLink == true)
        #expect(byName["link-to-nothing"]?.isDirectory == false)
        #expect(byName["pipe"]?.isSpecial == true)

        #expect(file?.isDirectory == false)
        #expect(file?.size == 1)
        #expect(folder?.isDirectory == true)
        #expect(missing == nil)
    }

    @Test func aFolderCopyLeavesOutLinksToFoldersAndPipes() async throws {
        let elsewhere = try TestFolder("elsewhere")
        try elsewhere.write("big-library.bin", "not part of the folder")
        try server.write("Project/code.swift", "code")
        try FileManager.default.createSymbolicLink(atPath: server.url("Project/vendor").path, withDestinationPath: elsewhere.url.path)
        try FileManager.default.createSymbolicLink(atPath: server.url("Project/loop").path, withDestinationPath: server.url("Project").path)
        #expect(mkfifo(server.url("Project/pipe").path, 0o600) == 0)
        let sftp = try await server.connect()

        let result = try await copy(server.path("Project"), from: sftp, to: local.fileSystem, at: "/Project")
        await sftp.close()

        #expect(local.tree() == ["/Project", "/Project/code.swift"])
        #expect(result.skipped == 3)
        #expect(result.problemCount == 0)
    }

    // MARK: Renaming and deleting

    @Test func renamesAndWontRenameOntoSomethingElse() async throws {
        try server.write("a.txt", "a")
        try server.write("b.txt", "b")
        try server.write("Folder/inside.txt", "inside")
        try server.makeFolder("Other")
        let sftp = try await server.connect()

        try await sftp.moveItem(at: server.path("a.txt"), to: server.path("c.txt"))
        #expect(server.tree() == ["/Folder", "/Folder/inside.txt", "/Other", "/b.txt", "/c.txt"])

        // Onto a file, onto a folder, and a folder onto a folder: all refused.
        await #expect(throws: (any Error).self) {
            try await sftp.moveItem(at: server.path("c.txt"), to: server.path("b.txt"))
        }
        await #expect(throws: (any Error).self) {
            try await sftp.moveItem(at: server.path("c.txt"), to: server.path("Other"))
        }
        await #expect(throws: (any Error).self) {
            try await sftp.moveItem(at: server.path("Folder"), to: server.path("Other"))
        }

        // Into a folder works, and a folder moves with what's in it.
        try await sftp.moveItem(at: server.path("c.txt"), to: server.path("Other/c.txt"))
        try await sftp.moveItem(at: server.path("Folder"), to: server.path("Other/Folder"))
        await sftp.close()

        #expect(try server.text("b.txt") == "b")
        #expect(server.tree() == ["/Other", "/Other/Folder", "/Other/Folder/inside.txt", "/Other/c.txt", "/b.txt"])
        #expect(try server.text("Other/c.txt") == "a")
    }

    @Test func makesAndRemovesFolders() async throws {
        try server.write("Full/a.txt", "a")
        let sftp = try await server.connect()

        try await sftp.createDirectory(at: server.path("New Folder"))
        #expect(server.exists("New Folder"))

        // Only an empty folder goes, and a file isn't a folder.
        await #expect(throws: (any Error).self) { try await sftp.removeDirectory(at: server.path("Full")) }
        await #expect(throws: (any Error).self) { try await sftp.removeDirectory(at: server.path("Full/a.txt")) }
        // A folder isn't a file.
        await #expect(throws: (any Error).self) { try await sftp.removeFile(at: server.path("Full")) }

        try await sftp.removeDirectory(at: server.path("New Folder"))
        await sftp.close()

        #expect(server.tree() == ["/Full", "/Full/a.txt"])
    }

    @Test func deletingAFolderLeavesWhatItsLinksPointAt() async throws {
        let outside = try TestFolder("outside")
        try outside.write("keep.txt", "keep")
        try outside.write("Sub/also.txt", "also")
        try server.write("Old/a.txt", "a")
        try server.write("Old/Deeper/b.txt", "b")
        try server.write("Old/.hidden", "h")
        try FileManager.default.createSymbolicLink(atPath: server.url("Old/link").path, withDestinationPath: outside.url.path)
        try FileManager.default.createSymbolicLink(atPath: server.url("Old/Deeper/file-link").path, withDestinationPath: outside.url("keep.txt").path)
        try FileManager.default.createSymbolicLink(atPath: server.url("Old/dangling").path, withDestinationPath: "/nowhere/at/all")
        try server.write("stay.txt", "stay")
        let sftp = try await server.connect()

        try await RemoteDelete.delete(at: server.path("Old"), on: sftp)
        await sftp.close()

        #expect(server.tree() == ["/stay.txt"])
        #expect(outside.tree() == ["/Sub", "/Sub/also.txt", "/keep.txt"])
        #expect(try outside.text("keep.txt") == "keep")
    }

    @Test func deletingALinkToAFolderDeletesOnlyTheLink() async throws {
        let outside = try TestFolder("outside")
        try outside.write("keep.txt", "keep")
        try FileManager.default.createSymbolicLink(atPath: server.url("shortcut").path, withDestinationPath: outside.url.path)
        try server.write("stay.txt", "stay")
        let sftp = try await server.connect()

        // On its own it looks like any folder.
        #expect(try await sftp.entry(at: server.path("shortcut"))?.isDirectory == true)
        try await RemoteDelete.delete(at: server.path("shortcut"), on: sftp)
        await sftp.close()

        #expect(server.tree() == ["/stay.txt"])
        #expect(outside.tree() == ["/keep.txt"])
    }

    @Test func replacingALinkLeavesWhatItPointedAt() async throws {
        let outside = try TestFolder("outside")
        try outside.write("original.txt", "original")
        try FileManager.default.createSymbolicLink(atPath: server.url("notes.txt").path, withDestinationPath: outside.url("original.txt").path)
        try local.write("notes.txt", "new")
        let sftp = try await server.connect()

        try await copy("/notes.txt", from: local.fileSystem, to: sftp, at: server.path("notes.txt"), replace: true)
        await sftp.close()

        #expect(try server.text("notes.txt") == "new")
        #expect(try outside.text("original.txt") == "original")
    }

    // MARK: Speed

    /// Not a pass or fail: writes how fast a big file moves to and from a
    /// server on this Mac, which is the most this code can do with no network
    /// in the way.
    @Test func measuresSpeed() async throws {
        let megabytes = 256
        try local.write("big.bin", TestFolder.bytes(megabytes * 1_048_576))
        let sftp = try await server.connect()
        let clock = ContinuousClock()

        let up = try await clock.measure {
            try await copy("/big.bin", from: local.fileSystem, to: sftp, at: server.path("big.bin"))
        }
        let down = try await clock.measure {
            try await copy(server.path("big.bin"), from: sftp, to: local.fileSystem, at: "/back.bin")
        }
        await sftp.close()

        #expect(FileManager.default.contentsEqual(atPath: local.url("big.bin").path, andPath: local.url("back.bin").path))
        let upSpeed = Double(megabytes) / (up / .seconds(1))
        let downSpeed = Double(megabytes) / (down / .seconds(1))
        let report = String(format: "SFTP on this Mac, %d MB file: upload %.0f MB/s, download %.0f MB/s\n", megabytes, upSpeed, downSpeed)
        print(report)
        let reportURL = FileManager.default.temporaryDirectory.appendingPathComponent("unibrow-tests/sftp-speed.txt")
        try? report.write(to: reportURL, atomically: true, encoding: .utf8)
    }
}

/// Whole transfers through the queue and the shared SSH connection, against
/// the same real server.
@MainActor
@Suite(.enabled(if: LoopbackSSHServer.isEnabled), .serialized)
struct SFTPTransferJobTests {
    let server: LoopbackSSHServer
    let local: TestFolder
    let pool = SSHConnectionPool(idleTimeout: .zero)

    init() throws {
        server = try LoopbackSSHServer()
        local = try TestFolder("local")
    }

    /// The server as a transfer reaches it, signing in with the test's key.
    private func serverConnector() -> PlaceConnector {
        let connection = server.savedConnection()
        let username = server.username
        let key = server.privateKey
        let pool = pool
        return PlaceConnector(key: "sftp|" + connection.id.uuidString, name: connection.name) {
            try await PlaceConnection.openSFTPForTransfer(
                connection,
                authentication: { .ed25519(username: username, privateKey: key) },
                pool: pool
            )
        }
    }

    private func waitForConnectionsToClose() async {
        for _ in 0..<250 where pool.openConnectionCount > 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func aJobUploadsAndDownloadsOverTheSharedConnection() async throws {
        // As if a window had connected to it and the key was approved there.
        SSHKnownHostsStore.trust(server.hostKey, host: "127.0.0.1", port: server.port)
        defer { SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port) }
        let photo = TestFolder.bytes(2_500_000)
        try local.write("Album/a.jpg", photo)
        try local.write("Album/Sub/b.txt", "b")
        let remote = serverConnector()
        let queue = TransferQueue()

        let upload = TransferJob(
            request: .init(
                source: .localFolder(local.url), sourcePath: "/Album",
                destination: remote, destinationPath: server.path("Album"),
                replaceExisting: false
            ),
            direction: .upload
        )
        queue.add(upload)
        #expect(await upload.waitUntilOver() == .finished)
        #expect(server.tree() == ["/Album", "/Album/Sub", "/Album/Sub/b.txt", "/Album/a.jpg"])
        #expect(try server.data("Album/a.jpg") == photo)
        #expect(upload.isFolder == true)
        #expect(upload.progress.filesDone == 2)

        let download = TransferJob(
            request: .init(
                source: remote, sourcePath: server.path("Album/a.jpg"),
                destination: .localFolder(local.url), destinationPath: "/copy.jpg",
                replaceExisting: false
            ),
            direction: .download,
            localURL: local.url("copy.jpg")
        )
        queue.add(download)
        #expect(await download.waitUntilOver() == .finished)
        #expect(try local.data("copy.jpg") == photo)

        // Nothing is left holding the connection open.
        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
        #expect(pool.activity.isEmpty)
    }

    @Test func aTransferWontTrustAServerNobodyApproved() async throws {
        // No window ever connected to this server, so its key isn't trusted,
        // and a transfer has nobody to ask.
        SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port)
        try local.write("a.txt", "a")
        let queue = TransferQueue()

        let upload = TransferJob(
            request: .init(
                source: .localFolder(local.url), sourcePath: "/a.txt",
                destination: serverConnector(), destinationPath: server.path("a.txt"),
                replaceExisting: false
            ),
            direction: .upload
        )
        queue.add(upload)
        let end = await upload.waitUntilOver()

        guard case .failed(let message) = end else {
            Issue.record("Expected the upload to fail, but it ended as \(end)")
            return
        }
        #expect(message.localizedCaseInsensitiveContains("host key"))
        #expect(server.tree() == [])
        #expect(SSHKnownHostsStore.knownKey(host: "127.0.0.1", port: server.port) == nil)
    }

    @Test func aTransferWontTrustAServerWhoseKeyChanged() async throws {
        // Trusted once, with a different key: what a server swapped for
        // another would look like.
        let other = try LoopbackSSHServer()
        SSHKnownHostsStore.trust(other.hostKey, host: "127.0.0.1", port: server.port)
        other.stop()
        defer { SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port) }
        try local.write("a.txt", "a")
        let queue = TransferQueue()

        let upload = TransferJob(
            request: .init(
                source: .localFolder(local.url), sourcePath: "/a.txt",
                destination: serverConnector(), destinationPath: server.path("a.txt"),
                replaceExisting: false
            ),
            direction: .upload
        )
        queue.add(upload)
        let end = await upload.waitUntilOver()

        guard case .failed = end else {
            Issue.record("Expected the upload to fail, but it ended as \(end)")
            return
        }
        #expect(server.tree() == [])
        // The key trusted before is still the one on record.
        #expect(SSHKnownHostsStore.knownKey(host: "127.0.0.1", port: server.port) == other.hostKey)
    }
}
