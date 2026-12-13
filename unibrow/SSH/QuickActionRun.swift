import Foundation
import Combine
import Citadel
import NIOCore

/// One run of a quick action: a snippet run on a machine without a terminal,
/// collecting what it prints. It uses the machine's shared SSH connection and
/// runs the command in the user's login shell, so PATH and the rest match a
/// terminal. The connection stays open until `close()` (the sheet closing), so
/// Run Again and Open in Terminal don't have to reconnect.
@MainActor
final class QuickActionRun: ObservableObject, Identifiable {
    enum State: Equatable {
        case connecting
        case running
        case finished(exitCode: Int)
        case failed(String)
        case stopped
    }

    /// Output kept, in characters. Anything earlier is dropped.
    static let maxOutput = 200_000

    let id = UUID()
    let snippet: SSHSnippet
    let machineName: String
    let connection: SavedSSHConnection

    @Published private(set) var state: State = .connecting
    @Published private(set) var output = ""
    /// True once early output was dropped to stay under `maxOutput`.
    @Published private(set) var isTruncated = false
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?

    private let password: String
    private let pool: SSHConnectionPool
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    private var task: Task<Void, Never>?
    /// The current `execute` call. An older one that's still winding down
    /// (stopped, or replaced by Run Again) leaves the state and output alone.
    private var currentToken: UUID?
    /// The last run's connection, kept until `close()`.
    private var heldLease: SSHLease?
    private var isClosed = false

    init(snippet: SSHSnippet, machineName: String, connection: SavedSSHConnection, password: String, pool: SSHConnectionPool) {
        self.snippet = snippet
        self.machineName = machineName
        self.connection = connection
        self.password = password
        self.pool = pool
    }

    var isRunning: Bool {
        state == .connecting || state == .running
    }

    /// Runs the command (again), stopping one that's still running.
    func start() {
        guard !isClosed else { return }
        task?.cancel()
        task = Task { await execute() }
    }

    /// Stops waiting for the command. Its channel closes, which ends a command
    /// that's printing; one that prints nothing (like `sleep`) runs on until it
    /// finishes by itself.
    func stop() {
        task?.cancel()
        task = nil
        currentToken = nil
        if isRunning {
            state = .stopped
        }
        resolveHostKey(trusted: false)
    }

    /// Stops the command and lets go of the connection.
    func close() {
        isClosed = true
        stop()
        heldLease?.release()
        heldLease = nil
    }

    private func execute() async {
        let token = UUID()
        currentToken = token
        func isCurrent() -> Bool { currentToken == token }
        func set(_ newState: State) { if isCurrent() { state = newState } }

        state = .connecting
        output = ""
        isTruncated = false

        let command = Self.commandLine(for: snippet.command)
        var retried = false
        while true {
            var lease: SSHLease?
            var receivedAny = false
            // Set once the command's output ends: 0, or the code it failed with.
            var exitCode: Int?
            do {
                let acquired = try await pool.acquire(connection, password: password, purpose: .quickAction) { [weak self] challenge in
                    await self?.askToTrust(challenge) ?? false
                }
                lease = acquired
                // Stopped while connecting.
                if Task.isCancelled {
                    keep(acquired)
                    set(.stopped)
                    return
                }
                set(.running)
                try await acquired.client.withExec(command) { inbound, _ in
                    do {
                        for try await chunk in inbound {
                            receivedAny = true
                            guard isCurrent() else { continue }
                            switch chunk {
                            case .stdout(let buffer), .stderr(let buffer):
                                append(String(buffer: buffer))
                            }
                        }
                        exitCode = 0
                    } catch let failure as SSHClient.CommandFailed {
                        exitCode = failure.exitCode
                    }
                }
                keep(acquired)
                set(Task.isCancelled ? .stopped : .finished(exitCode: exitCode ?? 0))
                return
            } catch {
                if Task.isCancelled {
                    if let lease { keep(lease) }
                    set(.stopped)
                    return
                }
                // The command ran to the end, but closing its channel failed:
                // the server had closed it already, which Citadel reports as an error.
                if let exitCode {
                    if let lease { keep(lease) }
                    set(.finished(exitCode: exitCode))
                    return
                }
                lease?.release()
                // The shared connection died unnoticed (e.g. after a network
                // change): try once more on a new one.
                if !retried, !receivedAny, let lease, !lease.client.isConnected {
                    retried = true
                    set(.connecting)
                    continue
                }
                set(.failed(SSHSession.describe(error)))
                return
            }
        }
    }

    /// Holds on to the run's connection until `close()`, letting go of the previous one.
    private func keep(_ lease: SSHLease) {
        guard !isClosed, lease.client.isConnected else {
            lease.release()
            return
        }
        if heldLease !== lease {
            heldLease?.release()
        }
        heldLease = lease
    }

    // MARK: - Output

    private func append(_ text: String) {
        output += Self.strippingEscapes(text)
        if output.count > Self.maxOutput {
            output = String(output.suffix(Self.maxOutput))
            isTruncated = true
        }
    }

    /// Removes terminal color and cursor codes, which show as junk outside a terminal.
    nonisolated static func strippingEscapes(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{1B}(\\[[0-?]*[ -/]*[@-~]|\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)|[@-Z\\\\-_])",
            with: "",
            options: .regularExpression
        )
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    }

    /// Runs `command` in the user's login shell (`$SHELL -l -c`), so tools set
    /// up in their profile (Homebrew, Docker, …) are found as in a terminal.
    static func commandLine(for command: String) -> String {
        let normalized = command.replacingOccurrences(of: "\r\n", with: "\n")
        return "exec $SHELL -l -c " + DirectTransferScripts.quote(normalized)
    }

    // MARK: - Host key approval

    func resolveHostKey(trusted: Bool) {
        pendingHostKey = nil
        hostKeyContinuation?.resume(returning: trusted)
        hostKeyContinuation = nil
    }

    private func askToTrust(_ challenge: SSHHostKeyChallenge) async -> Bool {
        resolveHostKey(trusted: false)
        return await withCheckedContinuation { continuation in
            hostKeyContinuation = continuation
            pendingHostKey = challenge
        }
    }
}
