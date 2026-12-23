import Citadel
import CryptoKit
import Foundation
import Testing

/// A terminal's shell and a quick action's run, against a real OpenSSH server
/// on this Mac (see `LoopbackSSHServer`). Off unless
/// `UNIBROW_SFTP_SERVER_TESTS=1`.
///
/// The shell is whichever one the account running the tests logs in with, so
/// everything typed here is something sh, bash, zsh and fish all take.
@MainActor
@Suite(.enabled(if: LoopbackSSHServer.isEnabled), .serialized)
struct TerminalServerTests {
    let server: LoopbackSSHServer
    let pool = SSHConnectionPool(idleTimeout: .zero)

    init() throws {
        server = try LoopbackSSHServer()
    }

    // MARK: Helpers

    /// What a shell has printed so far.
    private final class Screen {
        private(set) var text = ""

        func take(_ bytes: ArraySlice<UInt8>) {
            text += String(decoding: bytes, as: UTF8.self)
        }

        func shows(_ wanted: String, within seconds: Double = 20) async -> Bool {
            await TerminalServerTests.until(seconds) { self.text.contains(wanted) }
        }
    }

    private static func until(_ seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private func until(_ seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
        await Self.until(seconds, condition)
    }

    /// As if the server's key had been approved in a window.
    private func trust() {
        SSHKnownHostsStore.trust(server.hostKey, host: "127.0.0.1", port: server.port)
    }

    private func forget() {
        SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port)
    }

    private func signIn() -> () -> SSHAuthenticationMethod {
        let server = server
        return { server.authentication }
    }

    /// A key the server has never heard of.
    private func strangersKey() -> () -> SSHAuthenticationMethod {
        let username = server.username
        let key = Curve25519.Signing.PrivateKey()
        return { .ed25519(username: username, privateKey: key) }
    }

    private func makeSession(authentication: (() -> SSHAuthenticationMethod)? = nil) -> (SSHSession, Screen) {
        let session = SSHSession(connection: server.savedConnection(), pool: pool, authentication: authentication ?? signIn())
        let screen = Screen()
        session.onOutput = { screen.take($0) }
        return (session, screen)
    }

    private func makeRun(
        _ command: String,
        answeringPasswords: Bool = false,
        authentication: (() -> SSHAuthenticationMethod)? = nil
    ) -> (QuickActionRun, Screen) {
        let run = QuickActionRun(
            snippet: SSHSnippet(name: "Test", command: command),
            machineName: "Test Server",
            connection: server.savedConnection(),
            pool: pool,
            answeringPasswords: answeringPasswords,
            authentication: authentication ?? signIn()
        )
        let screen = Screen()
        run.onOutput = { screen.take($0) }
        run.resize(columns: 100, rows: 30)
        return (run, screen)
    }

    private func type(_ line: String, into session: SSHSession) {
        session.send(Array((line + "\r").utf8))
    }

    private func waitForConnectionsToClose() async {
        _ = await until(5) { pool.openConnectionCount == 0 }
    }

    // MARK: A terminal's shell

    @Test func aShellTakesWhatIsTypedAndEndsWhenToldTo() async throws {
        trust()
        defer { forget() }
        let (session, screen) = makeSession()
        session.resize(columns: 100, rows: 30)
        session.connect()
        #expect(session.state == .connecting)
        #expect(await until { session.state == .connected })

        // Typed once the shell is at its prompt, as "Open Terminal Here" does.
        session.sendWhenReady(Array("printf 'uni%sbrow\\n' X\r".utf8))
        #expect(await screen.shows("uniXbrow"))

        // The shell's terminal is the size the view said, and follows it.
        type("stty size", into: session)
        #expect(await screen.shows("30 100"))
        session.resize(columns: 90, rows: 20)
        try await Task.sleep(for: .milliseconds(400))
        type("stty size", into: session)
        #expect(await screen.shows("20 90"))

        type("exit", into: session)
        #expect(await until {
            if case .closed = session.state { return true }
            return false
        })
        #expect(session.state == .closed(message: nil))
        #expect(!session.signInWasRefused)

        // The same window can open another.
        let before = screen.text.count
        session.connect()
        #expect(await until { session.state == .connected })
        session.sendWhenReady(Array("printf 'ag%sin\\n' a\r".utf8))
        #expect(await screen.shows("again"))
        #expect(screen.text.count > before)

        // A shell that ends with a code of its own is an ordinary end too.
        type("exit 7", into: session)
        #expect(await until {
            if case .closed = session.state { return true }
            return false
        })
        #expect(session.state == .closed(message: nil))

        // And so is hanging up from this side.
        session.connect()
        #expect(await until { session.state == .connected })
        session.disconnect()
        #expect(session.state == .closed(message: nil))
        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
    }

    @Test func aServerSeenForTheFirstTimeAsksBeforeAnythingIsSent() async throws {
        forget()
        defer { forget() }
        let (session, _) = makeSession()
        session.connect()
        #expect(await until { session.pendingHostKey != nil })
        let challenge = try #require(session.pendingHostKey)
        #expect(challenge.fingerprint == SSHKnownHostsStore.fingerprint(ofOpenSSHKey: server.hostKey))
        #expect(!challenge.isChangedKey)
        #expect(session.state == .connecting)

        // Saying no ends it, and nothing is remembered.
        session.resolveHostKey(trusted: false)
        #expect(await until {
            if case .closed(let message?) = session.state { return message.contains("not trusted") }
            return false
        })
        #expect(SSHKnownHostsStore.knownKey(host: "127.0.0.1", port: server.port) == nil)
        #expect(!session.signInWasRefused)

        // Saying yes connects, and the key is remembered for next time.
        session.connect()
        #expect(await until { session.pendingHostKey != nil })
        session.resolveHostKey(trusted: true)
        #expect(await until { session.state == .connected })
        #expect(SSHKnownHostsStore.knownKey(host: "127.0.0.1", port: server.port) == server.hostKey)
        session.disconnect()
        await waitForConnectionsToClose()
    }

    @Test func aSignInTheServerTurnsDownIsToldApart() async throws {
        trust()
        defer { forget() }
        let (session, _) = makeSession(authentication: strangersKey())
        session.connect()
        #expect(await until {
            if case .closed = session.state { return true }
            return false
        })
        // So the window can ask for another password rather than only say it failed.
        #expect(session.signInWasRefused)
        #expect(session.state == .closed(message: "Authentication failed. Check the username and password."))
        await waitForConnectionsToClose()
    }

    // MARK: A quick action

    @Test func aQuickActionShowsOnlyWhatItPrintedAndHowItEnded() async throws {
        trust()
        defer { forget() }
        let (run, screen) = makeRun("printf 'one\\ntwo\\n'; sh -c 'exit 3'")
        #expect(run.state == .connecting)
        run.start()
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .finished(exitCode: 3))
        #expect(run.hasOutput)
        #expect(run.output == "one\ntwo\n")
        #expect(!run.signInWasRefused)
        // The view gets the same, as a terminal's bytes, and none of the typed line.
        #expect(await screen.shows("one\r\ntwo\r\n"))
        #expect(!screen.text.contains("UNIBROW_"))
        #expect(!screen.text.contains("base64"))

        // Run Again starts over.
        run.start()
        #expect(await until { run.isRunning })
        #expect(run.output.isEmpty)
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .finished(exitCode: 3))
        #expect(run.output == "one\ntwo\n")
        run.close()
        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
    }

    @Test func aQuickActionThatPrintsNothingSaysSo() async throws {
        trust()
        defer { forget() }
        let (run, _) = makeRun("true")
        run.start()
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .finished(exitCode: 0))
        #expect(!run.hasOutput)
        run.close()
        await waitForConnectionsToClose()
    }

    @Test func aQuickActionCanBeStoppedHalfWay() async throws {
        trust()
        defer { forget() }
        let (run, screen) = makeRun("printf 'star%sed\\n' t; sleep 60; echo finished")
        run.start()
        #expect(await screen.shows("started", within: 40))
        #expect(run.state == .running)
        run.stop()
        #expect(run.state == .stopped)
        #expect(run.handOff() == nil)
        run.close()
        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
    }

    @Test func openInTerminalCarriesOnInTheSameShell() async throws {
        trust()
        defer { forget() }
        let folder = server.path()
        let command = "cd \(DirectTransferScripts.quote(folder)) && echo arrived"
        let (run, _) = makeRun(command)
        run.start()
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .finished(exitCode: 0))

        let handoff = try #require(run.handOff())
        let (session, screen) = makeSession()
        #expect(session.adopt(handoff))
        #expect(session.state == .connected)
        // The terminal starts with the command as if it had been typed there,
        // and what it printed.
        #expect(await screen.shows(command))
        #expect(screen.text.contains("arrived"))
        #expect(!screen.text.contains("UNIBROW_"))

        // The same shell: it's still in the folder the command went to.
        session.sendWhenReady(Array("printf 'in:%s\\n' \"$PWD\"\r".utf8))
        #expect(await screen.shows("in:\(folder)"))
        // The run has let go of it: closing the run leaves the terminal open.
        run.close()
        type("printf 'still%shere\\n' -", into: session)
        #expect(await screen.shows("still-here"))

        // A session that has a shell takes no other.
        #expect(run.handOff() == nil)
        session.disconnect()
        await waitForConnectionsToClose()
        #expect(pool.openConnectionCount == 0)
    }

    /// Stands in for `sudo`, which the account running the tests may not
    /// have: it asks the way `sudo` does (with `SUDO_PROMPT`, its terminal not
    /// echoing), up to three times, and takes only "hunter2".
    private static let pretendSudo = """
        sh -c 'i=0; while [ $i -lt 3 ]; do i=$((i+1)); stty -echo; printf %s "$SUDO_PROMPT"; read -r p; stty echo; echo; \
        if [ "$p" = hunter2 ]; then echo granted; exit 0; fi; echo "Sorry, try again."; done; exit 1'
        """

    @Test func aPasswordPromptIsSpottedAndAnswered() async throws {
        trust()
        defer { forget() }
        let (run, screen) = makeRun(Self.pretendSudo, answeringPasswords: true)
        var prompts: [Int] = []
        run.onPasswordPrompt = { count in
            prompts.append(count)
            run.typePassword(count == 1 ? "wrong" : "hunter2")
        }
        run.start()
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .finished(exitCode: 0))
        #expect(prompts == [1, 2])
        #expect(run.output.contains("Sorry, try again."))
        #expect(run.output.contains("granted"))
        // Neither the marker nor what was typed at the prompt is shown.
        #expect(!screen.text.contains("UNIBROW_"))
        #expect(!screen.text.contains("hunter2"))
        #expect(!screen.text.contains("wrong"))
        run.close()
        await waitForConnectionsToClose()
    }

    @Test func aQuickActionWindowLeavesTheUsualPasswordPrompt() async throws {
        trust()
        defer { forget() }
        let (run, _) = makeRun("sh -c 'printf \"[%s]\\n\" \"$SUDO_PROMPT\"'")
        run.start()
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .finished(exitCode: 0))
        #expect(run.output == "[]\n")
        run.close()
        await waitForConnectionsToClose()
    }

    @Test func aQuickActionWhoseSignInIsTurnedDownSaysSo() async throws {
        trust()
        defer { forget() }
        let (run, _) = makeRun("true", authentication: strangersKey())
        run.start()
        #expect(await until(40) { !run.isRunning })
        #expect(run.state == .failed("Authentication failed. Check the username and password."))
        #expect(run.signInWasRefused)
        run.close()
        await waitForConnectionsToClose()
    }
}
