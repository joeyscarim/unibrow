import Citadel
import Foundation
import NIOCore

/// How to open a way of running shell scripts on one machine.
///
/// Like `PlaceConnector`, whoever needs one opens their own, so a copy that a
/// machine is doing by itself can be watched whatever the windows do next.
nonisolated struct ShellConnector: Sendable {
    /// The same for every connector to the same machine.
    let key: String
    /// What to call the machine, e.g. "nas".
    let name: String
    let open: @MainActor @Sendable () async throws -> MachineShell
}

/// A machine's shell, open. Scripts run through `sh`, whatever the login
/// shell is.
nonisolated struct MachineShell: Sendable {
    /// Runs a script and returns what it printed, all of it or not at all:
    /// it throws rather than return part of an answer.
    let run: @MainActor @Sendable (_ script: String) async throws -> String
    /// Lets go of the connection.
    let close: @MainActor @Sendable () -> Void

    /// How long a machine gets to answer something that takes it no time.
    static let usualWait = Duration.seconds(30)

    /// Runs a script, giving up if the machine hasn't answered within
    /// `limit`, or as soon as the task asking is cancelled. Either way the
    /// machine may still be running it.
    @MainActor
    func run(_ script: String, within limit: Duration?) async throws -> String {
        let run = run
        return try await Waiting.wait(atMost: limit) { try await run(script) }
    }
}

/// Waiting for things that can't be hurried: a machine that has gone quiet
/// says nothing for as long as the network takes to notice, which is minutes.
nonisolated enum Waiting {
    /// It took longer than it was given.
    struct TookTooLong: LocalizedError {
        var errorDescription: String? { "The machine didn't answer in time." }
    }

    /// What `work` comes to, unless it takes longer than `limit` or the task
    /// waiting is cancelled first. `work` is told to stop then, but isn't
    /// waited for, since much of what's waited on here takes no notice. What
    /// it comes to in the end goes to `late`.
    @MainActor
    static func wait<Value: Sendable>(
        atMost limit: Duration?,
        for work: @escaping @MainActor @Sendable () async throws -> Value,
        late: (@MainActor @Sendable (Value) -> Void)? = nil
    ) async throws -> Value {
        try Task.checkCancellation()
        let working = Task { try await work() }
        let (results, continuation) = AsyncStream<Result<Value, Error>>.makeStream()
        Task {
            continuation.yield(await working.result)
            continuation.finish()
        }
        var timer: Task<Void, Never>?
        if let limit {
            timer = Task {
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                continuation.yield(.failure(TookTooLong()))
                continuation.finish()
            }
        }
        defer { timer?.cancel() }

        var outcome: Result<Value, Error>?
        // Ends with nothing when this task is cancelled.
        for await result in results {
            outcome = result
            break
        }
        if case .success(let value)? = outcome { return value }
        if case .failure(let error)? = outcome, !(error is TookTooLong) { throw error }
        // Given up on, one way or the other.
        working.cancel()
        if let late {
            Task {
                if let value = try? await working.value { late(value) }
            }
        }
        if case .failure(let error)? = outcome { throw error }
        throw CancellationError()
    }
}

extension ShellConnector {
    /// A machine over SSH, on its shared connection.
    ///
    /// `askToTrust` shows the server's key to the person when it's new or
    /// has changed. Without it there's nobody to ask, so such a key is
    /// refused: the machine's key was trusted when a window first connected.
    static func ssh(
        _ connection: SavedSSHConnection,
        authentication: @escaping @Sendable () -> SSHAuthenticationMethod,
        pool: SSHConnectionPool,
        askToTrust: (@Sendable (SSHHostKeyChallenge) async -> Bool)? = nil
    ) -> ShellConnector {
        ShellConnector(key: connection.id.uuidString, name: connection.name) {
            let lease = try await pool.acquire(
                connection,
                authentication: authentication,
                purpose: .sendTo,
                askToTrust: askToTrust ?? { _ in false }
            )
            return MachineShell(
                run: { script in
                    var printed = ByteBuffer()
                    do {
                        let output = try await lease.client.executeCommandStream(DirectTransferScripts.shellCommand(script))
                        for try await piece in output {
                            if case .stdout(let bytes) = piece { printed.writeImmutableBuffer(bytes) }
                        }
                    } catch is SSHClient.CommandFailed {
                        // The scripts say how they got on in what they
                        // print. One that ended badly without printing
                        // anything reads as no answer.
                    }
                    // A cancelled wait stops reading early. That isn't the
                    // whole answer, so it isn't passed off as one.
                    try Task.checkCancellation()
                    return String(buffer: printed)
                },
                close: { lease.release() }
            )
        }
    }

    /// The same, signing in with a password.
    static func ssh(
        _ connection: SavedSSHConnection,
        password: String,
        pool: SSHConnectionPool,
        askToTrust: (@Sendable (SSHHostKeyChallenge) async -> Bool)? = nil
    ) -> ShellConnector {
        let username = connection.username
        return ssh(
            connection,
            authentication: { .passwordBased(username: username, password: password) },
            pool: pool,
            askToTrust: askToTrust
        )
    }
}

#if DEBUG && os(macOS)
/// Stand-ins for machines with SSH, so copies that one machine sends to
/// another can be tried without a server: by the tests, and by the Mac app's
/// window check.
///
/// Each machine is a folder on this Mac for its home, with `sh` run here for
/// its shell. A script named `ssh` stands in for the real one. It "signs in"
/// to another made-up machine when that one's `authorized_keys` lists the
/// key it was given, and runs the command here with that machine's home.
/// Nothing leaves this Mac, and the real `~/.ssh` is never read or written:
/// every script is run with `HOME` set to the made-up one.
nonisolated struct MadeUpMachines: Sendable {
    /// Holds `bin/ssh` and a home folder for each machine.
    let root: URL

    init(in root: URL) throws {
        self.root = root
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homes, withIntermediateDirectories: true)
        let ssh = bin.appendingPathComponent("ssh")
        try Self.ssh.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    }

    private var homes: URL {
        root.appendingPathComponent("homes", isDirectory: true)
    }

    /// The home folder of the machine at `host`, made if it isn't there.
    @discardableResult
    func home(of host: String) -> URL {
        let home = homes.appendingPathComponent(host, isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    /// Makes copies between the machines crawl, so one can be caught
    /// half-way. Only what goes through `ssh` slows down. Turning it off
    /// speeds up copies already going, too.
    func setSlow(_ slow: Bool) {
        let flag = root.appendingPathComponent("slow")
        if slow {
            FileManager.default.createFile(atPath: flag.path, contents: nil)
        } else {
            try? FileManager.default.removeItem(at: flag)
        }
    }

    /// The machine at `host`, as a shell to run scripts on.
    func shell(at host: String, name: String, key: String = UUID().uuidString) -> ShellConnector {
        let home = home(of: host)
        let root = root
        return ShellConnector(key: key, name: name) {
            MachineShell(
                run: { script in try await Self.run(script, home: home, root: root) },
                close: {}
            )
        }
    }

    @concurrent
    private static func run(_ script: String, home: URL, root: URL) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", sshAsAFunction + script]
        process.currentDirectoryURL = home
        // Only the made-up `ssh`, and only the made-up home.
        process.environment = [
            "HOME": home.path,
            "PATH": root.appendingPathComponent("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "UNIBROW_MADE_UP": root.path,
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Read to the end before waiting, or a script that prints a lot
        // would wait for ever on a full pipe.
        let printed = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return String(decoding: printed, as: UTF8.self)
    }

    /// Makes `ssh` the stand-in for every shell the scripts go on to start,
    /// by reading it rather than running it. Being on the `PATH` is enough
    /// outside the sandbox, but a sandboxed app may not run a script that
    /// it wrote itself. (Functions only reach other shells where `sh` is
    /// bash, which it is on a Mac unless someone has changed it.)
    private static let sshAsAFunction = #"""
    ssh() { sh "$UNIBROW_MADE_UP/bin/ssh" "$@"; }
    if [ -n "$BASH_VERSION" ]; then export -f ssh; fi

    """#

    /// What stands in for `ssh`: takes the options the real one is given,
    /// checks the key against the other machine's `authorized_keys`, and
    /// runs the command with that machine's home.
    private static let ssh = #"""
    #!/bin/sh
    # A stand-in for ssh, for Unibrow's tests and window check. Nothing leaves this Mac.
    key=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -i) key="$2"; shift 2;;
        -p|-o) shift 2;;
        *) break;;
      esac
    done
    target="$1"; shift
    host="${target#*@}"
    home="$UNIBROW_MADE_UP/homes/$host"
    if [ ! -d "$home" ]; then
      echo "ssh: Could not resolve hostname $host: nodename nor servname provided, or not known" >&2; exit 255
    fi
    if [ -z "$key" ] || ! grep -qxF "$(cat "$key.pub" 2>/dev/null)" "$home/.ssh/authorized_keys" 2>/dev/null; then
      echo "$target: Permission denied (publickey,password)." >&2; exit 255
    fi
    if [ -f "$UNIBROW_MADE_UP/slow" ]; then
      # Looks at the switch between pieces, so turning it off speeds up a copy already going.
      /usr/bin/perl -e '$| = 1; $slow = shift; while (sysread(STDIN, $b, 65536)) { print $b; select(undef, undef, undef, 0.05) if -e $slow }' "$UNIBROW_MADE_UP/slow" | HOME="$home" sh -c "$*"
    else
      HOME="$home" exec sh -c "$*"
    fi
    """#
}
#endif
