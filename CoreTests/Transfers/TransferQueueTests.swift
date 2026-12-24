import Combine
import Foundation
import Testing

/// Jobs and the queue, with folders on this Mac standing in for servers.
@MainActor
@Suite struct TransferQueueTests {
    let source: TestFolder
    let destination: TestFolder

    init() throws {
        source = try TestFolder("source")
        destination = try TestFolder("destination")
    }

    /// A connector to a test folder that misbehaves as `faults` says.
    private func connector(
        _ folder: TestFolder,
        faults: @escaping @Sendable (_ timesOpened: Int) -> FaultyFileSystem.Faults = { _ in .init() }
    ) -> PlaceConnector {
        let opened = Counter()
        return PlaceConnector(key: "test|" + folder.url.path, name: "Test") {
            FaultyFileSystem(folder.fileSystem, faults: faults(opened.next()))
        }
    }

    private func job(
        _ path: String,
        to destinationPath: String? = nil,
        replace: Bool = false,
        from sourceConnector: PlaceConnector? = nil,
        into destinationConnector: PlaceConnector? = nil
    ) -> TransferJob {
        TransferJob(
            request: .init(
                source: sourceConnector ?? connector(source),
                sourcePath: path,
                destination: destinationConnector ?? connector(destination),
                destinationPath: destinationPath ?? path,
                replaceExisting: replace
            ),
            direction: .upload
        )
    }

    private var slowly: @Sendable (Int) -> FaultyFileSystem.Faults {
        { _ in .init(readDelay: .milliseconds(60)) }
    }

    /// So slow that a few megabytes take seconds, the first time it's
    /// connected to. A second try is quick.
    private var slowAtFirst: @Sendable (Int) -> FaultyFileSystem.Faults {
        { timesOpened in timesOpened == 1 ? .init(readDelay: .milliseconds(600)) : .init() }
    }

    /// Waits until `job` has copied part of its file, and says whether it's
    /// still going. Waiting a fixed time instead would depend on how busy
    /// the Mac is.
    private func isPartWayThrough(_ job: TransferJob) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while job.progress.bytesDone == 0, !job.state.isOver, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return job.state == .running && job.progress.bytesDone > 0
    }

    @Test func aJobCopiesAFileAndFinishes() async throws {
        try source.write("a.txt", "hello")
        let queue = TransferQueue()
        let copying = job("/a.txt")

        queue.add(copying)
        let end = await copying.waitUntilOver()

        #expect(end == .finished)
        #expect(try destination.text("a.txt") == "hello")
        #expect(copying.fractionComplete == 1)
        #expect(copying.progress.filesDone == 1)
        #expect(copying.isFolder == false)
        #expect(queue.activeCount == 0)
    }

    @Test func aJobCopiesAFolder() async throws {
        try source.write("Docs/a.txt", "a")
        try source.write("Docs/Sub/b.txt", "bb")
        let queue = TransferQueue()
        let copying = job("/Docs")

        queue.add(copying)

        #expect(await copying.waitUntilOver() == .finished)
        #expect(destination.tree() == ["/Docs", "/Docs/Sub", "/Docs/Sub/b.txt", "/Docs/a.txt"])
        #expect(copying.isFolder == true)
        #expect(copying.progress.filesTotal == 2)
        #expect(copying.progress.bytesTotal == 3)
    }

    @Test func runsOnlySoManyAtOnce() async throws {
        let queue = TransferQueue(limit: 2)
        var jobs: [TransferJob] = []
        for number in 0..<5 {
            try source.write("\(number).bin", TestFolder.bytes(3 * 1024 * 1024, seed: UInt64(number + 1)))
            jobs.append(job("/\(number).bin", from: connector(source, faults: slowly)))
        }

        for copying in jobs { queue.add(copying) }
        var mostAtOnce = 0
        while queue.activeCount > 0 {
            mostAtOnce = max(mostAtOnce, queue.runningCount)
            #expect(queue.runningCount <= 2)
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(mostAtOnce == 2)
        #expect(jobs.allSatisfy { $0.state == .finished })
        for number in 0..<5 {
            #expect(try destination.data("\(number).bin") == source.data("\(number).bin"))
        }
    }

    @Test func twoCopiesToTheSameFileTakeTurns() async throws {
        try source.write("first.bin", TestFolder.bytes(3 * 1024 * 1024, seed: 1))
        try source.write("second.bin", TestFolder.bytes(3 * 1024 * 1024, seed: 2))
        let queue = TransferQueue(limit: 4)
        let first = job("/first.bin", to: "/same.bin", replace: true, from: connector(source, faults: slowly))
        let second = job("/second.bin", to: "/same.bin", replace: true, from: connector(source, faults: slowly))

        queue.add(first)
        queue.add(second)
        while queue.activeCount > 0 {
            #expect(!(first.state == .running && second.state == .running))
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(first.state == .finished)
        #expect(second.state == .finished)
        // The later one wins, whole.
        #expect(try destination.data("same.bin") == source.data("second.bin"))
        #expect(destination.tree() == ["/same.bin"])
    }

    @Test func knowsWhichJobsWouldCollide() {
        let intoFolder = job("/Docs", to: "/Backup/Docs")
        let fileInside = job("/a.txt", to: "/Backup/Docs/a.txt")
        let sibling = job("/b.txt", to: "/Backup/Docs2")
        let elsewhere = job("/a.txt", to: "/Backup/Docs/a.txt", into: connector(source))

        #expect(TransferQueue.overlap(intoFolder, fileInside))
        #expect(TransferQueue.overlap(fileInside, intoFolder))
        #expect(TransferQueue.overlap(fileInside, fileInside))
        #expect(!TransferQueue.overlap(intoFolder, sibling))
        #expect(!TransferQueue.overlap(fileInside, elsewhere))

        // Most servers take these for the same file and the same folder.
        let otherCapitals = job("/a.txt", to: "/backup/DOCS/A.TXT")
        #expect(TransferQueue.overlap(fileInside, otherCapitals))
        #expect(TransferQueue.overlap(intoFolder, otherCapitals))
        #expect(!TransferQueue.overlap(sibling, otherCapitals))
    }

    @Test func cancellingARunningJobCleansUpAndItCanBeTriedAgain() async throws {
        let contents = TestFolder.bytes(8 * 1024 * 1024)
        try source.write("big.bin", contents)
        let queue = TransferQueue()
        let copying = job("/big.bin", from: connector(source, faults: slowAtFirst))

        queue.add(copying)
        #expect(await isPartWayThrough(copying))
        queue.cancel(copying)

        #expect(await copying.waitUntilOver() == .cancelled)
        #expect(destination.tree().isEmpty)
        #expect(queue.activeCount == 0)

        queue.retry(copying)
        #expect(await copying.waitUntilOver() == .finished)
        #expect(try destination.data("big.bin") == contents)
        #expect(destination.tree() == ["/big.bin"])
    }

    @Test func cancellingAJobThatIsWaitingNeverStartsIt() async throws {
        try source.write("a.bin", TestFolder.bytes(4 * 1024 * 1024))
        try source.write("b.txt", "b")
        let queue = TransferQueue(limit: 1)
        let running = job("/a.bin", from: connector(source, faults: slowly))
        let waiting = job("/b.txt")

        queue.add(running)
        queue.add(waiting)
        #expect(waiting.state == .waiting)
        queue.cancel(waiting)

        #expect(waiting.state == .cancelled)
        #expect(await running.waitUntilOver() == .finished)
        #expect(!destination.exists("b.txt"))
    }

    @Test func cancellingWhileConnectingDoesntWaitForTheServer() async throws {
        try source.write("a.txt", "a")
        let asked = Counter()
        let closed = Counter()
        let unreachable = PlaceConnector(key: "test|slow", name: "Slow") {
            asked.next()
            // A server that takes its time answering, whatever happens here.
            await Task.detached { try? await Task.sleep(for: .seconds(2)) }.value
            return ClosingFileSystem(TestFolderBox.shared.fileSystem(for: "late"), closed: closed)
        }
        let queue = TransferQueue()
        let copying = job("/a.txt", into: unreachable)

        queue.add(copying)
        // The job has got as far as connecting to it.
        #expect(await eventually { asked.value == 1 })
        let started = ContinuousClock.now
        queue.cancel(copying)

        #expect(await copying.waitUntilOver() == .cancelled)
        // Well before the two seconds the server takes.
        #expect(ContinuousClock.now - started < .milliseconds(1500))
        // The connection that turned up late is closed, not left open.
        #expect(await eventually { closed.value == 1 })
    }

    @Test func aSourceThatIsGoneFails() async throws {
        let queue = TransferQueue()
        let copying = job("/nope.txt")

        queue.add(copying)

        #expect(await copying.waitUntilOver() == .failed("“nope.txt” isn't there any more."))
    }

    @Test func aConnectionThatWontOpenFails() async throws {
        try source.write("a.txt", "a")
        let refusing = PlaceConnector(key: "test|refusing", name: "Refusing") {
            throw POSIXError(.ECONNREFUSED)
        }
        let queue = TransferQueue()
        let copying = job("/a.txt", into: refusing)

        queue.add(copying)

        guard case .failed = await copying.waitUntilOver() else {
            Issue.record("expected the job to fail, got \(copying.state)")
            return
        }
    }

    @Test func aFolderWithAProblemSaysSoAndTryingAgainFinishesIt() async throws {
        try source.write("Docs/a.txt", "a")
        try source.write("Docs/b.txt", "bb")
        try source.write("Docs/c.txt", "ccc")
        // The first connection can't read b.txt; later ones can.
        let flaky = connector(source) { timesOpened in
            timesOpened == 1 ? .init(failReadOf: "/Docs/b.txt") : .init()
        }
        let queue = TransferQueue()
        let copying = job("/Docs", from: flaky)

        queue.add(copying)
        guard case .failed(let message) = await copying.waitUntilOver() else {
            Issue.record("expected the job to fail, got \(copying.state)")
            return
        }
        #expect(message.hasPrefix("1 item couldn't be copied."))
        #expect(copying.progress.problems.map(\.name) == ["b.txt"])
        #expect(destination.tree() == ["/Docs", "/Docs/a.txt", "/Docs/c.txt"])

        queue.retry(copying)
        #expect(await copying.waitUntilOver() == .finished)
        #expect(destination.tree() == ["/Docs", "/Docs/a.txt", "/Docs/b.txt", "/Docs/c.txt"])
        #expect(copying.progress.problemCount == 0)
        #expect(copying.progress.filesDone == 3)
    }

    @Test func clearingKeepsWhatIsStillGoing() async throws {
        try source.write("a.txt", "a")
        try source.write("big.bin", TestFolder.bytes(6 * 1024 * 1024))
        let queue = TransferQueue(limit: 2)
        let quick = job("/a.txt")
        let slow = job("/big.bin", from: connector(source, faults: slowAtFirst))

        queue.add(quick)
        queue.add(slow)
        _ = await quick.waitUntilOver()
        queue.clearFinished()

        #expect(queue.jobs.map(\.id) == [slow.id])
        queue.remove(slow)
        #expect(queue.jobs.count == 1, "a running job can't be removed")
        queue.cancel(slow)
        _ = await slow.waitUntilOver()
        queue.remove(slow)
        #expect(queue.jobs.isEmpty)
    }

    @Test func tellsListenersWhenAJobEnds() async throws {
        try source.write("a.txt", "a")
        let queue = TransferQueue()
        let copying = job("/a.txt")
        var endedIDs: [UUID] = []
        let listening = queue.ended.sink { endedIDs.append($0.id) }

        queue.add(copying)
        await queue.waitUntilIdle()

        #expect(endedIDs == [copying.id])
        listening.cancel()
    }

    // MARK: The step after the copy

    @Test func theFinishingStepRunsOnceEverythingIsCopied() async throws {
        try source.write("a.txt", "hello")
        let queue = TransferQueue()
        let copying = job("/a.txt")
        let seen = Counter()
        copying.finishing = { [destination] in
            // The file is whole by now.
            if (try? destination.text("a.txt")) == "hello" { seen.next() }
        }

        queue.add(copying)

        #expect(await copying.waitUntilOver() == .finished)
        #expect(seen.value == 1)
    }

    @Test func aFinishingStepThatFailsFailsTheJobAndTryingAgainRunsItAgain() async throws {
        try source.write("a.txt", "hello")
        let queue = TransferQueue()
        let copying = job("/a.txt")
        let tries = Counter()
        copying.finishing = {
            if tries.next() == 1 { throw CocoaError(.fileWriteNoPermission) }
        }

        queue.add(copying)
        guard case .failed = await copying.waitUntilOver() else {
            Issue.record("the job should have failed")
            return
        }
        #expect(try destination.text("a.txt") == "hello", "what was copied stays")

        queue.retry(copying)
        #expect(await copying.waitUntilOver() == .finished)
        #expect(tries.value == 2)
    }

    @Test func theFinishingStepIsSkippedWhenTheCopyFailsOrIsStopped() async throws {
        try source.write("big.bin", TestFolder.bytes(8 * 1024 * 1024))
        let queue = TransferQueue()
        let seen = Counter()

        let missing = job("/nothing-here.txt")
        missing.finishing = { seen.next() }
        queue.add(missing)
        guard case .failed = await missing.waitUntilOver() else {
            Issue.record("a missing source should fail")
            return
        }

        let stopped = job("/big.bin", from: connector(source, faults: slowAtFirst))
        stopped.finishing = { seen.next() }
        queue.add(stopped)
        #expect(await isPartWayThrough(stopped))
        queue.cancel(stopped)
        #expect(await stopped.waitUntilOver() == .cancelled)

        #expect(seen.value == 0)
    }
}

nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }

    var value: Int { lock.withLock { count } }
}

/// Hands out file systems on temporary folders that live as long as the tests.
nonisolated final class TestFolderBox: @unchecked Sendable {
    static let shared = TestFolderBox()
    private let lock = NSLock()
    private var folders: [String: TestFolder] = [:]

    func fileSystem(for label: String) -> LocalFileSystem {
        lock.withLock {
            if let folder = folders[label] { return folder.fileSystem }
            let folder = try! TestFolder(label)
            folders[label] = folder
            return folder.fileSystem
        }
    }
}

/// Counts how many times it's closed.
nonisolated final class ClosingFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let base: any RemoteFileSystem
    private let closed: Counter

    init(_ base: any RemoteFileSystem, closed: Counter) {
        self.base = base
        self.closed = closed
    }

    func contentsOfDirectory(at path: String) async throws -> [RemoteFileEntry] { try await base.contentsOfDirectory(at: path) }
    func read(_ path: String, range: Range<Int64>) async throws -> Data { try await base.read(path, range: range) }
    func size(of path: String) async throws -> Int64 { try await base.size(of: path) }
    func createDirectory(at path: String) async throws { try await base.createDirectory(at: path) }
    func makeParallelConnection() async throws -> any RemoteFileSystem { self }
    func close() async {
        closed.next()
        await base.close()
    }
    func entry(at path: String) async throws -> RemoteFileEntry? { try await base.entry(at: path) }
    func openForWriting(_ path: String, replacing existingPath: String?) async throws -> any RemoteFileWriter {
        try await base.openForWriting(path, replacing: existingPath)
    }
    func removeFile(at path: String) async throws { try await base.removeFile(at: path) }
    func removeDirectory(at path: String) async throws { try await base.removeDirectory(at: path) }
    func moveItem(at path: String, to newPath: String) async throws { try await base.moveItem(at: path, to: newPath) }
    func setModificationDate(_ date: Date, of path: String) async throws { try await base.setModificationDate(date, of: path) }
}
