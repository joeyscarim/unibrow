import Citadel
import Foundation
import Testing

/// One machine copying straight to another, with two real OpenSSH servers on
/// this Mac for the machines and the real `ssh` between them (see
/// `LoopbackSSHServer`). Off unless `UNIBROW_SFTP_SERVER_TESTS=1`.
///
/// `DirectCopyTests` covers the copying itself with a stand-in for `ssh`.
/// This is for what only the real one can show: what it says when it's turned
/// down, that a key set up for it lets it in, and that a copy over it stops
/// cleanly.
@MainActor
@Suite(.enabled(if: LoopbackSSHServer.isEnabled), .serialized)
struct DirectCopyServerTests {
    /// The machine that sends.
    let nas: LoopbackSSHServer
    /// The machine it sends to.
    let mini: LoopbackSSHServer
    let pool = SSHConnectionPool(idleTimeout: .zero)

    init() throws {
        nas = try LoopbackSSHServer()
        mini = try LoopbackSSHServer()
    }

    // MARK: Helpers

    /// A server as this Mac reaches it to run scripts, signing in with the
    /// test's key.
    private func shell(_ server: LoopbackSSHServer, name: String) -> ShellConnector {
        let username = server.username
        let key = server.privateKey
        var connection = server.savedConnection()
        connection.name = name
        return .ssh(connection, authentication: { .ed25519(username: username, privateKey: key) }, pool: pool)
    }

    /// As if a window had connected to both and their keys were approved there.
    private func trustBoth() {
        SSHKnownHostsStore.trust(nas.hostKey, host: "127.0.0.1", port: nas.port)
        SSHKnownHostsStore.trust(mini.hostKey, host: "127.0.0.1", port: mini.port)
    }

    private func forgetBoth() {
        SSHKnownHostsStore.forget(host: "127.0.0.1", port: nas.port)
        SSHKnownHostsStore.forget(host: "127.0.0.1", port: mini.port)
    }

    private func sending(_ name: String, isFolder: Bool = false, replace: Bool = false, modified: Date? = nil) -> DirectCopy.Request {
        DirectCopy.Request(
            source: shell(nas, name: "NAS"),
            sourcePath: nas.path(name),
            destination: shell(mini, name: "Mini"),
            route: .init(username: mini.username, host: "127.0.0.1", port: mini.port),
            destinationFolder: mini.path(),
            name: name,
            isFolder: isFolder,
            replace: replace,
            modified: modified
        )
    }

    private func setUpKey() async throws {
        let sender = try await shell(nas, name: "NAS").open()
        let receiver = try await shell(mini, name: "Mini").open()
        defer {
            sender.close()
            receiver.close()
        }
        try await DirectCopy.setUpKey(on: sender, named: "NAS", for: receiver, named: "Mini")
    }

    private func check(_ request: DirectCopy.Request) async throws -> DirectCopy.Check {
        let sender = try await request.source.open()
        defer { sender.close() }
        return try await DirectCopy.check(request, on: sender)
    }

    private var jobFiles: [String] {
        let folder = nas.home.appendingPathComponent(".cache/unibrow-transfers")
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func waitForConnectionsToClose() async {
        for _ in 0..<250 where pool.openConnectionCount > 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// When the real `~/.ssh` was last written to, to show it wasn't.
    private var realSSHFolderChanged: Date? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let dates = ([folder] + names.map { folder.appendingPathComponent($0) }).compactMap {
            try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
        }
        return dates.max()
    }

    // MARK: Tests

    /// Setting up a key is offered when the real `ssh` says this, so it
    /// has to be what it says.
    @Test func untilAKeyIsSetUpTheRealSSHSaysPermissionDenied() async throws {
        trustBoth()
        defer { forgetBoth() }
        try nas.write("a.txt", "a")

        let result = try await check(sending("a.txt"))

        #expect(result.sourceIsThere)
        #expect(result.bytes == 1)
        #expect(result.needsKey)
        guard case .failed(let details) = result.login else {
            Issue.record("Expected signing in to fail, but it was \(result.login)")
            return
        }
        #expect(details.contains { $0.contains("Permission denied") })
        #expect(mini.tree() == [])
    }

    @Test func aKeySetUpForItLetsOneServerSendToTheOther() async throws {
        trustBoth()
        defer { forgetBoth() }
        let before = realSSHFolderChanged
        let contents = TestFolder.bytes(3_000_000)
        try nas.write("film.mkv", contents)
        try nas.write("Album/a.jpg", TestFolder.bytes(150_000))
        try nas.write("Album/Sub folder/b's.txt", "b")
        try nas.makeFolder("Album/Empty")
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        try await setUpKey()
        try await setUpKey()

        // The key is made in the sending server's own home, and listed
        // once in the receiving one's.
        let key = try String(contentsOf: nas.home.appendingPathComponent(".ssh/unibrow_transfers_ed25519.pub"), encoding: .utf8)
        let allowed = try String(contentsOf: mini.home.appendingPathComponent(".ssh/authorized_keys"), encoding: .utf8)
        #expect(key.hasPrefix("ssh-ed25519 "))
        #expect(allowed == key)
        #expect(try await check(sending("film.mkv")).login == .ok)

        let file = TransferProgress()
        try await DirectCopy(sending("film.mkv", modified: date)).run(progress: file)
        let folder = TransferProgress()
        try await DirectCopy(sending("Album", isFolder: true)).run(progress: folder)

        #expect(try mini.data("film.mkv") == contents)
        #expect(file.snapshot.bytesDone == 3_000_000)
        let attributes = try FileManager.default.attributesOfItem(atPath: mini.url("film.mkv").path)
        #expect(attributes[.modificationDate] as? Date == date)
        #expect(mini.tree() == nas.tree())
        #expect(folder.snapshot.bytesTotal == 150_001)
        #expect(jobFiles == [])

        // The sending server wrote down the receiving one's key, in its
        // own list, the first time it signed in.
        #expect(nas.knownHosts.contains("[127.0.0.1]:\(mini.port) "))
        #expect(nas.knownHosts.contains(mini.hostKey))
        // And none of it went near the real ~/.ssh.
        #expect(realSSHFolderChanged == before)

        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
        #expect(pool.activity.isEmpty)
    }

    @Test func stoppingACopyOverRealSSHLeavesNothingBehind() async throws {
        trustBoth()
        defer { forgetBoth() }
        try await setUpKey()
        try nas.write("big.bin", TestFolder.bytes(16_000_000))
        nas.setSlow(true)
        let progress = TransferProgress()
        let copy = DirectCopy(sending("big.bin"))

        let running = Task { try await copy.run(progress: progress) }
        #expect(await eventually(within: .seconds(20)) { progress.snapshot.bytesDone > 0 })
        running.cancel()

        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(mini.tree() == [])
        #expect(jobFiles == [])
        try await Task.sleep(for: .milliseconds(600))
        #expect(mini.tree() == [])
    }

    @Test func aDirectCopyInTheQueueUsesTheSharedConnections() async throws {
        trustBoth()
        defer { forgetBoth() }
        try await setUpKey()
        let contents = TestFolder.bytes(2_000_000)
        try nas.write("film.mkv", contents)
        let queue = TransferQueue()
        let copying = TransferJob(
            request: .init(
                source: .localFolder(nas.root, name: "NAS"), sourcePath: "/film.mkv",
                destination: .localFolder(mini.root, name: "Mini"), destinationPath: "/film.mkv",
                replaceExisting: false
            ),
            direction: .copy,
            direct: sending("film.mkv")
        )

        queue.add(copying)

        #expect(await copying.waitUntilOver() == .finished)
        #expect(try mini.data("film.mkv") == contents)
        #expect(copying.progress.bytesDone == 2_000_000)
        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
        #expect(pool.activity.isEmpty)
    }

    @Test func aDirectCopyWontTrustAServerNobodyApproved() async throws {
        // No window ever connected to these servers, so their keys aren't
        // trusted, and a copy in the queue has nobody to ask.
        forgetBoth()
        try nas.write("a.txt", "a")
        let progress = TransferProgress()

        let failure = await #expect(throws: (any Error).self) {
            try await DirectCopy(sending("a.txt")).run(progress: progress)
        }

        #expect(failure.map { FileErrorMessage.describe($0) }?.localizedCaseInsensitiveContains("host key") == true)
        #expect(mini.tree() == [])
        #expect(SSHKnownHostsStore.knownKey(host: "127.0.0.1", port: nas.port) == nil)
    }
}
