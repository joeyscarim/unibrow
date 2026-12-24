import Combine
import Foundation
import Testing

/// One machine copying straight to another, with made-up machines on this
/// Mac standing in for both (see `MadeUpMachines`). The real scripts run in
/// a real shell; only `ssh` is a stand-in, so nothing leaves this Mac and
/// the real `~/.ssh` is never touched.
@MainActor
@Suite struct DirectCopyTests {
    let machines: MadeUpMachines
    /// The machine that sends, and its disk.
    let nas: ShellConnector
    let nasDisk: TestFolder
    /// The machine it sends to, and its disk.
    let mini: ShellConnector
    let miniDisk: TestFolder

    private let root: TestFolder

    init() throws {
        root = try TestFolder("machines")
        machines = try MadeUpMachines(in: root.url)
        nas = machines.shell(at: "nas.local", name: "NAS")
        mini = machines.shell(at: "mini.local", name: "Mini")
        nasDisk = try TestFolder("nas-disk")
        miniDisk = try TestFolder("mini-disk")
    }

    // MARK: Helpers

    /// A copy from the NAS to the Mini.
    private func sending(
        _ path: String,
        into folder: String = "",
        as name: String? = nil,
        isFolder: Bool = false,
        replace: Bool = false,
        modified: Date? = nil,
        from source: ShellConnector? = nil
    ) -> DirectCopy.Request {
        DirectCopy.Request(
            source: source ?? nas,
            sourcePath: nasDisk.url(path).path,
            destination: mini,
            route: .init(username: "sam", host: "mini.local", port: 22),
            destinationFolder: miniDisk.url(folder).path,
            name: name ?? (path as NSString).lastPathComponent,
            isFolder: isFolder,
            replace: replace,
            modified: modified
        )
    }

    /// A copy from one folder on the NAS to another.
    private func copyingOnTheNAS(
        _ path: String,
        into folder: String,
        as name: String? = nil,
        isFolder: Bool = false,
        replace: Bool = false
    ) -> DirectCopy.Request {
        DirectCopy.Request(
            source: nas,
            sourcePath: nasDisk.url(path).path,
            destination: nil,
            route: nil,
            destinationFolder: nasDisk.url(folder).path,
            name: name ?? (path as NSString).lastPathComponent,
            isFolder: isFolder,
            replace: replace,
            modified: nil
        )
    }

    @discardableResult
    private func run(_ request: DirectCopy.Request) async throws -> TransferProgress.Snapshot {
        let progress = TransferProgress()
        try await DirectCopy(request).run(progress: progress)
        return progress.snapshot
    }

    /// What `run` says went wrong, or nil if nothing did.
    private func failure(of request: DirectCopy.Request) async -> String? {
        do {
            try await run(request)
            return nil
        } catch {
            return FileErrorMessage.describe(error)
        }
    }

    /// Lets the NAS sign in to the Mini, as Set Up does.
    private func setUpKey() async throws {
        let sender = try await nas.open()
        let receiver = try await mini.open()
        try await DirectCopy.setUpKey(on: sender, named: "NAS", for: receiver, named: "Mini")
    }

    /// The logs and such a copy keeps on the machine doing it while it runs.
    private var jobFiles: [String] {
        let folder = machines.home(of: "nas.local").appendingPathComponent(".cache/unibrow-transfers")
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func modified(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private func setModified(_ date: Date, _ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: On one machine

    @Test(arguments: [0, 1, 70_001, 3_000_000])
    func aMachineCopiesAFileToAnotherFolderOfItsOwn(size: Int) async throws {
        let contents = TestFolder.bytes(size)
        try nasDisk.write("Photos/a.jpg", contents)
        try nasDisk.makeFolder("Backup")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try setModified(date, nasDisk.url("Photos/a.jpg"))

        let progress = try await run(copyingOnTheNAS("Photos/a.jpg", into: "Backup"))

        #expect(try nasDisk.data("Backup/a.jpg") == contents)
        #expect(try nasDisk.data("Photos/a.jpg") == contents)
        // Nothing left under a temporary name, on the disk or among the logs.
        #expect(nasDisk.tree() == ["/Backup", "/Backup/a.jpg", "/Photos", "/Photos/a.jpg"])
        #expect(jobFiles == [])
        #expect(progress.bytesTotal == Int64(size))
        #expect(progress.bytesDone == Int64(size))
        #expect(try modified(nasDisk.url("Backup/a.jpg")) == date)
    }

    @Test func aMachineCopiesAFolderToAnotherFolderOfItsOwn() async throws {
        let photo = TestFolder.bytes(300_000)
        try nasDisk.write("Album/a.jpg", photo)
        try nasDisk.write("Album/Trip to Zürich/it's a “b” $HOME `file`.jpg", "b")
        try nasDisk.write("Album/Trip to Zürich/empty.txt", Data())
        try nasDisk.write("Album/.hidden", "h")
        try nasDisk.makeFolder("Album/Empty Folder")
        try nasDisk.makeFolder("Backup")

        let progress = try await run(copyingOnTheNAS("Album", into: "Backup", as: "Album copy", isFolder: true))

        let original = try TestFolder.tree(under: nasDisk.url("Album"))
        #expect(try TestFolder.tree(under: nasDisk.url("Backup/Album copy")) == original)
        #expect(original.count == 6)
        #expect(try nasDisk.data("Backup/Album copy/a.jpg") == photo)
        #expect(try nasDisk.text("Backup/Album copy/Trip to Zürich/it's a “b” $HOME `file`.jpg") == "b")
        #expect(try FileManager.default.contentsOfDirectory(atPath: nasDisk.url("Backup").path) == ["Album copy"])
        #expect(jobFiles == [])
        #expect(progress.bytesTotal == 300_002)
        #expect(progress.bytesDone == 300_002)
    }

    @Test func aFolderCantBeCopiedIntoItself() async throws {
        try nasDisk.write("Album/a.jpg", "a")
        try nasDisk.makeFolder("Album/Inner")

        let message = await failure(of: copyingOnTheNAS("Album", into: "Album/Inner", isFolder: true))

        #expect(message == "A folder can't be copied into itself.")
        #expect(nasDisk.tree() == ["/Album", "/Album/Inner", "/Album/a.jpg"])
    }

    /// Packing up a link would send the link, which points nowhere once it
    /// has arrived.
    @Test func aLinkToAFolderIsCopiedAsTheFolder() async throws {
        try nasDisk.write("Real/a.txt", "a")
        try nasDisk.link("Shortcut", to: nasDisk.url("Real").path)
        try nasDisk.makeFolder("Backup")

        try await run(copyingOnTheNAS("Shortcut", into: "Backup", isFolder: true))

        #expect(try nasDisk.text("Backup/Shortcut/a.txt") == "a")
        let kind = try FileManager.default.attributesOfItem(atPath: nasDisk.url("Backup/Shortcut").path)[.type] as? FileAttributeType
        #expect(kind == .typeDirectory)
    }

    @Test func whatIsntThereSaysSo() async throws {
        try nasDisk.makeFolder("Backup")

        let message = await failure(of: copyingOnTheNAS("gone.txt", into: "Backup"))

        #expect(message?.hasPrefix("Couldn't find it on NAS.") == true)
        #expect(message?.contains(nasDisk.url("gone.txt").path) == true)
        #expect(nasDisk.tree() == ["/Backup"])
        #expect(jobFiles == [])
    }

    // MARK: Names that are taken

    @Test func aFileThatsThereIsLeftAloneUnlessToldToReplaceIt() async throws {
        try nasDisk.write("notes.txt", "new")
        try nasDisk.write("Backup/notes.txt", "old")

        let message = await failure(of: copyingOnTheNAS("notes.txt", into: "Backup"))
        #expect(message == "Something with that name is already there.")
        #expect(try nasDisk.text("Backup/notes.txt") == "old")
        #expect(nasDisk.tree() == ["/Backup", "/Backup/notes.txt", "/notes.txt"])

        try await run(copyingOnTheNAS("notes.txt", into: "Backup", replace: true))
        #expect(try nasDisk.text("Backup/notes.txt") == "new")
        #expect(nasDisk.tree() == ["/Backup", "/Backup/notes.txt", "/notes.txt"])
        #expect(jobFiles == [])
    }

    /// `mv` would quietly put the file inside a folder of the same name.
    @Test(arguments: [false, true])
    func aFileNeverLandsInsideAFolderOfItsName(toAnotherMachine: Bool) async throws {
        try nasDisk.write("report", "a file")
        let request: DirectCopy.Request
        let disk: TestFolder
        if toAnotherMachine {
            try await setUpKey()
            try miniDisk.write("report/kept.txt", "kept")
            request = sending("report", replace: true)
            disk = miniDisk
        } else {
            try nasDisk.write("Backup/report/kept.txt", "kept")
            request = copyingOnTheNAS("report", into: "Backup", replace: true)
            disk = nasDisk
        }

        let message = await failure(of: request)

        #expect(message == "A folder with that name is already there.")
        let folder = toAnotherMachine ? "report" : "Backup/report"
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.url(folder).path) == ["kept.txt"])
        #expect(try disk.text(folder + "/kept.txt") == "kept")
    }

    @Test func replacingAFolderDeletesTheOneThatWasThere() async throws {
        try nasDisk.write("Album/new.jpg", "new")
        try nasDisk.write("Backup/Album/old.jpg", "old")

        let message = await failure(of: copyingOnTheNAS("Album", into: "Backup", isFolder: true))
        #expect(message == "Something with that name is already there.")
        #expect(try nasDisk.text("Backup/Album/old.jpg") == "old")

        try await run(copyingOnTheNAS("Album", into: "Backup", isFolder: true, replace: true))
        // Not merged: what was there has gone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: nasDisk.url("Backup/Album").path) == ["new.jpg"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: nasDisk.url("Backup").path) == ["Album"])
    }

    // MARK: To another machine

    @Test func untilAKeyIsSetUpTheOtherMachineTurnsItDown() async throws {
        try nasDisk.write("a.txt", "a")
        let request = sending("a.txt")

        let check = try await DirectCopy.check(request, on: nas.open())
        #expect(check.sourceIsThere)
        #expect(check.bytes == 1)
        #expect(check.needsKey)

        let message = await failure(of: request)
        #expect(message?.hasPrefix("NAS couldn't sign in to Mini.") == true)
        #expect(message?.contains("Permission denied") == true)
        #expect(miniDisk.tree() == [])
        #expect(jobFiles == [])
    }

    @Test func settingUpAKeyLetsOneMachineSendToTheOther() async throws {
        let contents = TestFolder.bytes(1_500_000)
        try nasDisk.write("Movies/film.mkv", contents)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        try await setUpKey()
        // Asked for twice, it's still only there once.
        try await setUpKey()

        let nasHome = machines.home(of: "nas.local")
        let miniHome = machines.home(of: "mini.local")
        let key = try String(contentsOf: nasHome.appendingPathComponent(".ssh/unibrow_transfers_ed25519.pub"), encoding: .utf8)
        let allowed = try String(contentsOf: miniHome.appendingPathComponent(".ssh/authorized_keys"), encoding: .utf8)
        #expect(key.hasPrefix("ssh-ed25519 "))
        #expect(key.contains("unibrow transfers from NAS"))
        #expect(allowed == key)
        // Each machine has only its own side of it.
        #expect(!FileManager.default.fileExists(atPath: miniHome.appendingPathComponent(".ssh/unibrow_transfers_ed25519").path))
        #expect(!FileManager.default.fileExists(atPath: nasHome.appendingPathComponent(".ssh/authorized_keys").path))

        let request = sending("Movies/film.mkv", modified: date)
        let check = try await DirectCopy.check(request, on: nas.open())
        #expect(check.login == .ok)

        let progress = try await run(request)

        #expect(try miniDisk.data("film.mkv") == contents)
        #expect(miniDisk.tree() == ["/film.mkv"])
        #expect(jobFiles == [])
        #expect(progress.bytesTotal == 1_500_000)
        #expect(progress.bytesDone == 1_500_000)
        #expect(try modified(miniDisk.url("film.mkv")) == date)
    }

    @Test func aFolderGoesToTheOtherMachineWhole() async throws {
        try await setUpKey()
        let photo = TestFolder.bytes(200_000)
        try nasDisk.write("Album/a.jpg", photo)
        try nasDisk.write("Album/Sub folder/b's.txt", "b")
        try nasDisk.write("Album/.hidden", "h")
        try nasDisk.makeFolder("Album/Empty")
        try miniDisk.makeFolder("Incoming")
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try setModified(date, nasDisk.url("Album/a.jpg"))

        let progress = try await run(sending("Album", into: "Incoming", isFolder: true))

        #expect(try TestFolder.tree(under: miniDisk.url("Incoming/Album")) == TestFolder.tree(under: nasDisk.url("Album")))
        #expect(try miniDisk.data("Incoming/Album/a.jpg") == photo)
        #expect(try FileManager.default.contentsOfDirectory(atPath: miniDisk.url("Incoming").path) == ["Album"])
        #expect(progress.bytesTotal == 200_002)
        // A folder's files keep their dates.
        #expect(try modified(miniDisk.url("Incoming/Album/a.jpg")) == date)
        #expect(jobFiles == [])
    }

    @Test func aFileThatsThereOnTheOtherMachineIsLeftAloneUnlessToldToReplaceIt() async throws {
        try await setUpKey()
        try nasDisk.write("notes.txt", "new")
        try miniDisk.write("notes.txt", "old")

        let message = await failure(of: sending("notes.txt"))
        #expect(message == "Something with that name is already there.")
        #expect(try miniDisk.text("notes.txt") == "old")
        #expect(miniDisk.tree() == ["/notes.txt"])

        try await run(sending("notes.txt", replace: true))
        #expect(try miniDisk.text("notes.txt") == "new")
        #expect(miniDisk.tree() == ["/notes.txt"])
    }

    /// Names go into shell scripts, where quotes and dollars mean something.
    @Test(arguments: [false, true])
    func aNameIsTakenAsItIsWhateverIsInIt(toAnotherMachine: Bool) async throws {
        let name = "it's a “quoted” $HOME `date` \\ *.txt"
        try nasDisk.write("Odd 'folder'/" + name, "odd")
        try nasDisk.makeFolder("Back 'up'")
        try miniDisk.makeFolder("In \"coming\"")

        if toAnotherMachine {
            try await setUpKey()
            try await run(sending("Odd 'folder'/" + name, into: "In \"coming\""))
            #expect(try miniDisk.text("In \"coming\"/" + name) == "odd")
            #expect(try FileManager.default.contentsOfDirectory(atPath: miniDisk.url("In \"coming\"").path) == [name])
        } else {
            try await run(copyingOnTheNAS("Odd 'folder'/" + name, into: "Back 'up'"))
            #expect(try nasDisk.text("Back 'up'/" + name) == "odd")
            #expect(try FileManager.default.contentsOfDirectory(atPath: nasDisk.url("Back 'up'").path) == [name])
        }
        #expect(jobFiles == [])
    }

    // MARK: Stopping, and losing touch

    /// Waits until some of the copy has arrived.
    private func isPartWayThrough(_ progress: TransferProgress) async -> Bool {
        await eventually(within: .seconds(20)) { progress.snapshot.bytesDone > 0 }
    }

    @Test(arguments: [false, true])
    func stoppingACopyLeavesNothingBehind(isFolder: Bool) async throws {
        try await setUpKey()
        if isFolder {
            try nasDisk.write("big/one.bin", TestFolder.bytes(8_000_000))
            try nasDisk.write("big/two.bin", TestFolder.bytes(8_000_000))
        } else {
            try nasDisk.write("big", TestFolder.bytes(16_000_000))
        }
        machines.setSlow(true)
        let progress = TransferProgress()
        let copy = DirectCopy(sending("big", isFolder: isFolder))

        let running = Task { try await copy.run(progress: progress) }
        #expect(await isPartWayThrough(progress))
        running.cancel()

        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(miniDisk.tree() == [])
        #expect(jobFiles == [])
        // Nothing was left running to write more of it afterwards.
        try await Task.sleep(for: .milliseconds(600))
        #expect(miniDisk.tree() == [])
    }

    /// A machine that can be made to stop answering.
    private final class Line {
        /// Refuses straight away, as a machine that's off the network does.
        var isDown = false
        /// Says nothing at all, as a connection does when it has died
        /// without either end noticing.
        var isQuiet = false
        /// How many times it was connected to, or tried.
        var connections = 0
        /// Every script the machine was given to run.
        var asked: [String] = []
    }

    private func through(_ line: Line, _ connector: ShellConnector) -> ShellConnector {
        ShellConnector(key: connector.key, name: connector.name) {
            line.connections += 1
            if line.isDown { throw DirectCopyError("No answer.") }
            let shell = try await connector.open()
            return MachineShell(
                run: { script in
                    if line.isDown { throw DirectCopyError("No answer.") }
                    if line.isQuiet { try await Task.sleep(for: .seconds(600)) }
                    line.asked.append(script)
                    return try await shell.run(script)
                },
                close: shell.close
            )
        }
    }

    /// As when a laptop sleeps, or leaves the network, part-way through.
    @Test func losingTouchLeavesTheCopyGoingAndTryingAgainPicksItUp() async throws {
        try await setUpKey()
        let contents = TestFolder.bytes(12_000_000)
        try nasDisk.write("film.mkv", contents)
        machines.setSlow(true)
        let line = Line()
        let progress = TransferProgress()
        let copy = DirectCopy(sending("film.mkv", from: through(line, nas)), patience: 1)

        let running = Task { try await copy.run(progress: progress) }
        #expect(await isPartWayThrough(progress))
        line.isDown = true

        let lost = await #expect(throws: DirectCopyError.self) { try await running.value }
        #expect(lost?.message.hasPrefix("Lost touch with NAS") == true)
        // The NAS is still sending: nothing was stopped or deleted.
        #expect(jobFiles.count == 2)

        machines.setSlow(false)
        line.isDown = false
        try await copy.run(progress: progress)

        #expect(try miniDisk.data("film.mkv") == contents)
        #expect(miniDisk.tree() == ["/film.mkv"])
        // The one copy, picked back up: a second beside it would have left
        // its own log.
        #expect(jobFiles == [])
        #expect(progress.snapshot.bytesDone == 12_000_000)
    }

    /// Stop has to mean the copy stopped. When the machine can't be told,
    /// it's still copying, and saying "Stopped" would be untrue.
    @Test func aCopyThatCantBeReachedToBeStoppedIsntSaidToHaveStopped() async throws {
        try await setUpKey()
        let contents = TestFolder.bytes(8_000_000)
        try nasDisk.write("film.mkv", contents)
        machines.setSlow(true)
        let line = Line()
        let progress = TransferProgress()
        let copy = DirectCopy(sending("film.mkv", from: through(line, nas)))

        let running = Task { try await copy.run(progress: progress) }
        #expect(await isPartWayThrough(progress))
        #expect(copy.isUnderWay)
        line.isDown = true
        running.cancel()

        let failure = await #expect(throws: DirectCopyError.self) { try await running.value }
        #expect(failure?.mayStillBeGoing == true)
        #expect(failure?.message.hasPrefix("Couldn't reach NAS to stop the copy") == true)
        // It wasn't stopped, and nothing of it was deleted.
        #expect(copy.isUnderWay)
        #expect(jobFiles.count == 2)

        // Trying again finds the same copy and sees it through.
        machines.setSlow(false)
        line.isDown = false
        try await copy.run(progress: progress)
        #expect(try miniDisk.data("film.mkv") == contents)
        #expect(miniDisk.tree() == ["/film.mkv"])
        #expect(jobFiles == [])
        #expect(!copy.isUnderWay)
    }

    /// A try that's stopped before it has got as far as the copy an earlier
    /// try left going still stops that copy.
    @Test func stoppingANewTryStopsTheCopyAnEarlierOneLeftGoing() async throws {
        try await setUpKey()
        try nasDisk.write("film.mkv", TestFolder.bytes(16_000_000))
        machines.setSlow(true)
        let line = Line()
        let progress = TransferProgress()
        let copy = DirectCopy(sending("film.mkv", from: through(line, nas)), patience: 1)

        let running = Task { try await copy.run(progress: progress) }
        #expect(await isPartWayThrough(progress))
        line.isDown = true
        await #expect(throws: DirectCopyError.self) { try await running.value }
        #expect(copy.isUnderWay)

        line.isDown = false
        let again = Task { try await copy.run(progress: progress) }
        again.cancel()

        await #expect(throws: CancellationError.self) { try await again.value }
        #expect(!copy.isUnderWay)
        #expect(miniDisk.tree() == [])
        #expect(jobFiles == [])
        try await Task.sleep(for: .milliseconds(600))
        #expect(miniDisk.tree() == [])
    }

    /// A dead connection says nothing for minutes. Nobody should have to
    /// wait that long to be told, or to stop.
    @Test func aMachineThatGoesQuietIsGivenUpOnRatherThanWaitedFor() async throws {
        try await setUpKey()
        let contents = TestFolder.bytes(8_000_000)
        try nasDisk.write("film.mkv", contents)
        machines.setSlow(true)
        let line = Line()
        let progress = TransferProgress()
        let copy = DirectCopy(sending("film.mkv", from: through(line, nas)), patience: 1, wait: .seconds(1))

        let running = Task { try await copy.run(progress: progress) }
        #expect(await isPartWayThrough(progress))
        line.isQuiet = true
        let wentQuiet = ContinuousClock.now

        let lost = await #expect(throws: DirectCopyError.self) { try await running.value }
        #expect(lost?.message.hasPrefix("Lost touch with NAS") == true)
        #expect(lost?.mayStillBeGoing == true)
        #expect(ContinuousClock.now - wentQuiet < .seconds(20))
        #expect(copy.isUnderWay)

        // Stopping a try that finds it still quiet doesn't hang either.
        let again = Task { try await copy.run(progress: progress) }
        try await Task.sleep(for: .milliseconds(200))
        let stopped = ContinuousClock.now
        again.cancel()
        let unreached = await #expect(throws: DirectCopyError.self) { try await again.value }
        #expect(unreached?.message.hasPrefix("Couldn't reach NAS to stop the copy") == true)
        #expect(ContinuousClock.now - stopped < .seconds(20))

        machines.setSlow(false)
        line.isQuiet = false
        try await copy.run(progress: progress)
        #expect(try miniDisk.data("film.mkv") == contents)
        #expect(jobFiles == [])
    }

    /// The receiving end is asked how much has arrived, and to delete it
    /// when the copy is stopped. With the receiver out of reach, neither
    /// may be asked of the sender in its place: the same path there is
    /// somebody's files.
    @Test func whatTheReceiverIsAskedIsNeverAskedOfTheSenderInstead() async throws {
        try await setUpKey()
        try nasDisk.write("film.mkv", TestFolder.bytes(16_000_000))
        machines.setSlow(true)
        let sender = Line()
        let receiver = Line()
        var request = sending("film.mkv", from: through(sender, nas))
        request.destination = through(receiver, mini)
        let progress = TransferProgress()
        let copy = DirectCopy(request, receiverRetryGap: .seconds(1))

        let running = Task { try await copy.run(progress: progress) }
        #expect(await isPartWayThrough(progress))
        receiver.isDown = true
        // Until it has tried the receiver again and not got through, and
        // then been round to ask how much has arrived once more.
        #expect(await soon(within: .seconds(20)) { receiver.connections >= 2 })
        try await Task.sleep(for: .milliseconds(2_500))
        running.cancel()

        await #expect(throws: CancellationError.self) { try await running.value }
        let partial = DirectTransferScripts.partialPath(folder: miniDisk.url.path, name: "film.mkv")
        let misdirected = sender.asked.filter {
            $0 == DirectTransferScripts.partialSize(partialPath: partial) || $0 == DirectTransferScripts.removePartialFolder(partialPath: partial)
        }
        #expect(misdirected == [])
        #expect(!sender.asked.isEmpty)
        // The receiving end deleted what it had when it was cut off.
        #expect(miniDisk.tree() == [])
        #expect(jobFiles == [])
    }

    // MARK: Before a copy

    @Test func aMachineSaysWhatKindOfSystemItIs() async throws {
        #expect(try await DirectCopy.system(of: nas.open(), named: "NAS") == "Darwin")

        // One that can't run the scripts says nothing they'd recognise.
        let other = MachineShell(run: { _ in "'sh' is not recognized as an internal or external command" }, close: {})
        let failure = await #expect(throws: DirectCopyError.self) { try await DirectCopy.system(of: other, named: "PC") }
        #expect(failure?.message.hasPrefix("PC didn't answer in a way Unibrow understands.") == true)

        let request = sending("a.txt")
        await #expect(throws: DirectCopyError.self) { try await DirectCopy.check(request, on: other) }
    }

    @Test func askingWhetherACopyCouldGoAheadDoesntAddUpTheFolder() async throws {
        try await setUpKey()
        try nasDisk.write("Album/a.jpg", TestFolder.bytes(5_000))
        try nasDisk.write("notes.txt", "notes")
        let shell = try await nas.open()

        let asked = try await DirectCopy.check(sending("Album", isFolder: true), on: shell, measuring: false)
        #expect(asked.sourceIsThere)
        #expect(asked.login == .ok)
        #expect(asked.bytes == nil)
        #expect(asked.isMac)

        let measured = try await DirectCopy.check(sending("Album", isFolder: true), on: shell)
        #expect(measured.bytes == 5_000)

        // A file's size costs nothing to ask, so it's always there.
        let file = try await DirectCopy.check(sending("notes.txt"), on: shell, measuring: false)
        #expect(file.bytes == 5)

        let gone = try await DirectCopy.check(sending("gone", isFolder: true), on: shell, measuring: false)
        #expect(!gone.sourceIsThere)
    }

    /// How a share's folder on its machine is told from some other folder:
    /// by what the share shows being in it.
    @Test func aFolderIsKnownByWhatsInIt() async throws {
        try nasDisk.write("Media/Films/a.mkv", "a")
        try nasDisk.write("Media/it's a “b” $HOME `date`.txt", "b")
        try nasDisk.makeFolder("Media/Music")
        try nasDisk.link("Media/dangling", to: "/nowhere/at/all")
        try nasDisk.makeFolder("Other")
        try nasDisk.makeFolder("Empty")
        let shell = try await nas.open()
        func look(_ folder: String, _ names: [String]) async throws -> DirectCopy.FolderState {
            try await DirectCopy.look(at: nasDisk.url(folder).path, expecting: names, on: shell)
        }
        let shown = ["Films", "it's a “b” $HOME `date`.txt", "Music", "dangling"]

        #expect(try await look("Media", shown) == .ok)
        // Things come and go between looking over SMB and looking here:
        // half is enough, less than half isn't.
        #expect(try await look("Media", ["Films", "Music", "new", "newer"]) == .ok)
        #expect(try await look("Media", ["Films", "new", "newer"]) == .notThere)
        #expect(try await look("Other", shown) == .notThere)
        #expect(try await look("Missing", shown) == .notThere)
        #expect(try await look("Missing", []) == .notThere)
        // A file isn't a folder.
        #expect(try await look("Media/Films/a.mkv", []) == .notThere)
        // An empty folder has nothing to be known by but being there.
        #expect(try await look("Empty", []) == .ok)
        // Names that couldn't be a file's aren't looked for, or run.
        #expect(try await look("Media", ["Films", "../Other", "a/b", ""]) == .ok)
    }

    @Test func aFolderThatCantBeAddedToOrLookedInSaysWhich() async throws {
        try nasDisk.write("Locked/a.txt", "a")
        try nasDisk.write("Shut/a.txt", "a")
        let shell = try await nas.open()
        func setMode(_ mode: Int, _ folder: String) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: nasDisk.url(folder).path)
        }
        try setMode(0o555, "Locked")
        try setMode(0o000, "Shut")
        // Back as they were, or the test's folder can't be cleared away.
        defer {
            try? setMode(0o755, "Locked")
            try? setMode(0o755, "Shut")
        }

        #expect(try await DirectCopy.look(at: nasDisk.url("Locked").path, expecting: ["a.txt"], on: shell) == .readOnly)
        // The right folder, but not one that can be told to be: said as
        // that, not as the wrong folder.
        #expect(try await DirectCopy.look(at: nasDisk.url("Shut").path, expecting: ["a.txt"], on: shell) == .closed)
    }

    /// What machines say about where their shares are, as they'd print it.
    @Test func aSharesFolderIsReadFromWhatTheMachineSays() {
        // Samba.
        #expect(DirectTransferScripts.sharePath(named: "Media", in: "home=/home/sam\ntestparm=/srv/media\n") == "/srv/media")
        #expect(DirectTransferScripts.sharePath(named: "Media", in: "home=/home/sam\nusershare=/home/sam/Shared Media\n") == "/home/sam/Shared Media")
        // Not a path: no answer, rather than a guess.
        #expect(DirectTransferScripts.sharePath(named: "Media", in: "home=/home/sam\ntestparm=%H/media\n") == nil)

        // macOS, where a share's name over SMB can differ from its own.
        let mac = """
        home=/Users/sam
        sharing=List of Share Points
        sharing=name:\t\tsam's Public Folder
        sharing=path:\t\t/Users/sam/Public
        sharing=\tsmb:\t{
        sharing=\t\tname:\tsam's Public Folder
        sharing=\t\tshared:\t1
        sharing=\t}
        sharing=
        sharing=name:\t\tTank
        sharing=path:\t\t/Volumes/Tank/Media Library
        sharing=\tsmb:\t{
        sharing=\t\tname:\tMedia
        sharing=\t\tshared:\t1
        sharing=\t\tguest access:\t0
        sharing=\t}
        """
        #expect(DirectTransferScripts.sharePath(named: "Media", in: mac) == "/Volumes/Tank/Media Library")
        #expect(DirectTransferScripts.sharePath(named: "media", in: mac) == "/Volumes/Tank/Media Library")
        #expect(DirectTransferScripts.sharePath(named: "Tank", in: mac) == "/Volumes/Tank/Media Library")
        #expect(DirectTransferScripts.sharePath(named: "sam's Public Folder", in: mac) == "/Users/sam/Public")
        // A Mac shares each home folder under its owner's name.
        #expect(DirectTransferScripts.sharePath(named: "sam", in: mac) == "/Users/sam")
        #expect(DirectTransferScripts.sharePath(named: "Documents", in: mac) == nil)
        #expect(DirectTransferScripts.sharePath(named: "Media", in: "") == nil)
    }

    // MARK: In the queue

    private func job(_ request: DirectCopy.Request) -> TransferJob {
        TransferJob(
            request: .init(
                source: .localFolder(nasDisk.url, name: "NAS"),
                sourcePath: "/" + (request.sourcePath as NSString).lastPathComponent,
                destination: .localFolder(miniDisk.url, name: "Mini"),
                destinationPath: "/" + request.name,
                replaceExisting: request.replace
            ),
            direction: .copy,
            direct: request
        )
    }

    /// Waits until some of the job's copy has arrived, and says whether
    /// it's still going.
    private func isPartWayThrough(_ job: TransferJob) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while job.progress.bytesDone == 0, !job.state.isOver, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return job.state == .running && job.progress.bytesDone > 0
    }

    @Test func aDirectCopyInTheQueueFinishesLikeAnyOther() async throws {
        try await setUpKey()
        try nasDisk.write("Album/a.jpg", TestFolder.bytes(400_000))
        let queue = TransferQueue()
        var ended: [UUID] = []
        let watching = queue.ended.sink { ended.append($0.id) }
        defer { watching.cancel() }
        let copying = job(sending("Album", isFolder: true))

        queue.add(copying)
        let end = await copying.waitUntilOver()

        #expect(end == .finished)
        #expect(copying.isDirect)
        #expect(copying.isFolder == true)
        #expect(copying.fractionComplete == 1)
        #expect(copying.progress.bytesTotal == 400_000)
        #expect(miniDisk.tree() == ["/Album", "/Album/a.jpg"])
        #expect(ended == [copying.id])
        #expect(queue.activeCount == 0)
    }

    @Test func stoppingADirectCopyInTheQueueCancelsItOnTheMachine() async throws {
        try await setUpKey()
        try nasDisk.write("big.bin", TestFolder.bytes(16_000_000))
        machines.setSlow(true)
        let queue = TransferQueue()
        let copying = job(sending("big.bin"))

        queue.add(copying)
        #expect(await isPartWayThrough(copying))
        queue.cancel(copying)
        let end = await copying.waitUntilOver()

        #expect(end == .cancelled)
        #expect(miniDisk.tree() == [])
        #expect(jobFiles == [])

        // Trying again does the whole copy, from the start.
        machines.setSlow(false)
        queue.retry(copying)
        #expect(await copying.waitUntilOver() == .finished)
        #expect(try miniDisk.data("big.bin").count == 16_000_000)
    }

    /// In the list, a copy that couldn't be told to stop isn't "Stopped".
    @Test func aQueuedCopyThatCouldntBeStoppedSaysSoAndCanBeTriedAgain() async throws {
        try await setUpKey()
        try nasDisk.write("big.bin", TestFolder.bytes(8_000_000))
        machines.setSlow(true)
        let line = Line()
        let queue = TransferQueue()
        let copying = job(sending("big.bin", from: through(line, nas)))

        queue.add(copying)
        #expect(await isPartWayThrough(copying))
        #expect(copying.carriesOnAlone)
        line.isDown = true
        queue.cancel(copying)
        let end = await copying.waitUntilOver()

        guard case .failed(let message) = end else {
            Issue.record("Expected it to say it couldn't be stopped, but it ended as \(end)")
            return
        }
        #expect(message.hasPrefix("Couldn't reach NAS to stop the copy"))
        #expect(!copying.carriesOnAlone)

        machines.setSlow(false)
        line.isDown = false
        queue.retry(copying)
        #expect(await copying.waitUntilOver() == .finished)
        #expect(try miniDisk.data("big.bin").count == 8_000_000)
        #expect(jobFiles == [])
    }

    /// Until the machine has been asked to start, there's nothing on it to
    /// carry on: quitting then would end the copy, not leave it going.
    @Test func aCopyOnlyCarriesOnAloneOnceTheMachineHasIt() async throws {
        try await setUpKey()
        try nasDisk.write("big.bin", TestFolder.bytes(8_000_000))
        machines.setSlow(true)
        let line = Line()
        line.isQuiet = true
        let queue = TransferQueue()
        let copying = job(sending("big.bin", from: through(line, nas)))

        queue.add(copying)
        try await Task.sleep(for: .milliseconds(300))
        #expect(copying.state == .running)
        #expect(!copying.carriesOnAlone)

        line.isQuiet = false
        queue.cancel(copying)
        #expect(await copying.waitUntilOver() == .cancelled)
        #expect(miniDisk.tree() == [])
        #expect(jobFiles == [])
    }

    @Test func aDirectCopyThatFailsSaysWhy() async throws {
        // No key was set up, and a job in the queue has nobody to ask.
        try nasDisk.write("a.txt", "a")
        let queue = TransferQueue()
        let copying = job(sending("a.txt"))

        queue.add(copying)
        let end = await copying.waitUntilOver()

        guard case .failed(let message) = end else {
            Issue.record("Expected the copy to fail, but it ended as \(end)")
            return
        }
        #expect(message.hasPrefix("NAS couldn't sign in to Mini."))
        #expect(miniDisk.tree() == [])
    }
}

/// Waits for something only the main actor can look at, checking often.
@MainActor
private func soon(within timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

extension TestFolder {
    /// Every file and folder under `folder`, as paths from it, sorted.
    static func tree(under folder: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).map { "/" + $0 }.sorted()
    }
}

/// Waiting no longer than a limit for things that can't be hurried.
@MainActor
@Suite struct WaitingTests {
    /// Far more than anything here should take. Every test in the run shares
    /// the main actor, and on a slow machine it can be held up for seconds
    /// before a waiting task gets its turn, so a tighter limit fails at random.
    private static let plenty: Duration = .seconds(60)

    @Test func whatComesInTimeIsHandedBack() async throws {
        let value = try await Waiting.wait(atMost: Self.plenty) {
            try await Task.sleep(for: .milliseconds(20))
            return 7
        }
        #expect(value == 7)
        let unhurried = try await Waiting.wait(atMost: nil) { "no limit" }
        #expect(unhurried == "no limit")
    }

    @Test func whatFailsFailsTheSame() async {
        let failure = await #expect(throws: DirectCopyError.self) {
            try await Waiting.wait(atMost: Self.plenty) { () -> Int in throw DirectCopyError("No.") }
        }
        #expect(failure?.message == "No.")
    }

    @Test func whatTakesTooLongIsGivenUpOn() async {
        let late = Late()
        let began = ContinuousClock.now

        await #expect(throws: Waiting.TookTooLong.self) {
            try await Waiting.wait(atMost: .milliseconds(100)) {
                // Takes no notice of being told to stop, as a command on a
                // quiet connection doesn't.
                try? await Task.sleep(for: .seconds(600))
                try? await Task.sleep(for: .milliseconds(200))
                return "late"
            } late: { late.value = $0 }
        }

        #expect(ContinuousClock.now - began < Self.plenty)
        // What it came to in the end isn't lost: it's handed over, to be closed.
        #expect(await soon { late.value == "late" })
    }

    @Test func itStopsWaitingWhenTheTaskIsCancelled() async {
        let late = Late()
        let waiting = Task {
            try await Waiting.wait(atMost: nil) {
                try? await Task.sleep(for: .seconds(600))
                return "late"
            } late: { late.value = $0 }
        }
        try? await Task.sleep(for: .milliseconds(50))
        let cancelled = ContinuousClock.now
        waiting.cancel()

        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(ContinuousClock.now - cancelled < Self.plenty)
        #expect(await soon { late.value == "late" })
    }

    @Test func aTaskCancelledAlreadyDoesntStart() async {
        let late = Late()
        let waiting = Task {
            try? await Task.sleep(for: .seconds(600))
            return try await Waiting.wait(atMost: nil) {
                late.value = "started"
                return 1
            }
        }
        waiting.cancel()

        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(late.value == nil)
    }

    private final class Late {
        var value: String?
    }
}
