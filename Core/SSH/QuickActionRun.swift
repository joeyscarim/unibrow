import Foundation
import Combine
import Citadel
import NIOCore
import NIOSSH

/// One run of a quick action: a snippet run on a machine in a terminal sized to
/// the sheet, so it prints its colors and fits its width as in the Terminal tab.
/// It runs in the shell a terminal opens on the machine's shared SSH connection,
/// so PATH, aliases and the rest match. Only the command's output is shown (see
/// `QuickActionScript`). Afterwards the shell stays open at a prompt until
/// `close()` (the sheet closing), so Open in Terminal can carry on in it.
@MainActor
final class QuickActionRun: ObservableObject, Identifiable {
    enum State: Equatable {
        case connecting
        case running
        case finished(exitCode: Int)
        case failed(String)
        case stopped
    }

    /// Output kept for Copy, in characters. Anything earlier is dropped.
    nonisolated static let maxOutput = 200_000
    /// Raw output kept while no view shows it yet, in bytes.
    private static let maxPendingOutput = 1_000_000

    let id = UUID()
    let snippet: SSHSnippet
    let machineName: String
    let connection: SavedSSHConnection
    /// Whether `sudo` is asked to say when it wants a password (see
    /// `QuickActionScript.typedLine(for:answeringPasswords:)`), so that
    /// `onPasswordPrompt` can answer it with `typePassword(_:)`. Off for the
    /// quick action window, which shows `sudo`'s own prompt.
    let answersPasswords: Bool

    /// Called each time `sudo` asks for a password, with how many times it
    /// has asked in this run: more than once means the last one was wrong.
    var onPasswordPrompt: ((Int) -> Void)?

    @Published private(set) var state: State = .connecting
    /// True once the command printed something.
    @Published private(set) var hasOutput = false
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?
    /// Whether the run failed because the server turned the sign-in down, so
    /// another password may be all it needs. Set before `state` says failed.
    private(set) var signInWasRefused = false
    /// What the command printed, without colors, for Copy. The latest `maxOutput` characters.
    var output: String { printed.text }
    private var printed = CommandOutput()

    /// Receives the terminal bytes to show. Set by the sheet's terminal view.
    var onOutput: ((ArraySlice<UInt8>) -> Void)? {
        didSet {
            guard let onOutput, !pendingOutput.isEmpty else { return }
            onOutput(pendingOutput[...])
            pendingOutput.removeAll()
        }
    }
    private var pendingOutput: [UInt8] = []

    /// The sheet's size in characters, which the command's terminal gets.
    private var columns = 80
    private var rows = 24
    private var hasViewSize = false

    private let authentication: () -> SSHAuthenticationMethod
    private let pool: SSHConnectionPool
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    /// Connecting and opening the shell.
    private var task: Task<Void, Never>?
    /// Waits for the shell's prompt, then types the command.
    private var typingTask: Task<Void, Never>?
    /// The current run. An older one that's still winding down (stopped, or
    /// replaced by Run Again) leaves the state and output alone.
    private var currentToken: UUID?
    private var shell: ShellChannel?
    private var parser = QuickActionOutputParser(script: QuickActionScript())
    private var lastShellOutputAt: Date?
    /// The last run's connection, kept until `close()`.
    private var heldLease: SSHLease?
    private var isClosed = false

    /// Signs in with this password.
    convenience init(snippet: SSHSnippet, machineName: String, connection: SavedSSHConnection, password: String, pool: SSHConnectionPool) {
        let username = connection.username
        self.init(snippet: snippet, machineName: machineName, connection: connection, pool: pool) {
            .passwordBased(username: username, password: password)
        }
    }

    /// Signs in the way `authentication` says, asked each time it connects:
    /// the Mac's quick action window, where a password typed after a refusal
    /// is the one Run Again uses, and a server started to test against,
    /// which takes a key.
    init(
        snippet: SSHSnippet,
        machineName: String,
        connection: SavedSSHConnection,
        pool: SSHConnectionPool,
        answeringPasswords: Bool = false,
        authentication: @escaping () -> SSHAuthenticationMethod
    ) {
        self.snippet = snippet
        self.machineName = machineName
        self.connection = connection
        self.authentication = authentication
        self.pool = pool
        self.answersPasswords = answeringPasswords
    }

    var isRunning: Bool {
        state == .connecting || state == .running
    }

    /// Runs the command (again), stopping one that's still running.
    func start() {
        guard !isClosed else { return }
        cancelCurrent()
        task = Task { await execute() }
    }

    /// Stops the command: its terminal closes, which hangs it up.
    func stop() {
        cancelCurrent()
        if isRunning {
            state = .stopped
        }
    }

    /// Stops the command, closes its shell and lets go of the connection.
    func close() {
        isClosed = true
        stop()
        heldLease?.release()
        heldLease = nil
    }

    /// Hands the shell, at its prompt after the command, to a terminal session
    /// to carry on in. Nil unless the command finished and the shell is still open.
    func handOff() -> QuickActionHandoff? {
        guard case .finished = state, parser.phase == .after,
              let shell, shell.isOpen, let lease = heldLease else { return nil }
        currentToken = nil
        typingTask?.cancel()
        typingTask = nil
        shell.onOutput = nil
        shell.onClose = nil
        self.shell = nil
        heldLease = nil
        let screen = parser.header + QuickActionScript.echo(of: snippet.command) + parser.output + parser.tail
        return QuickActionHandoff(shell: shell, lease: lease, screen: screen, columns: columns, rows: rows)
    }

    private func cancelCurrent() {
        currentToken = nil
        task?.cancel()
        task = nil
        typingTask?.cancel()
        typingTask = nil
        shell?.close()
        shell = nil
        resolveHostKey(trusted: false)
    }

    private func execute() async {
        let token = UUID()
        currentToken = token
        func isCurrent() -> Bool { currentToken == token }
        func set(_ newState: State) { if isCurrent() { state = newState } }

        state = .connecting
        signInWasRefused = false
        printed = CommandOutput()
        hasOutput = false
        parser = QuickActionOutputParser(script: QuickActionScript())
        lastShellOutputAt = nil
        // A clean screen, without a cursor: nothing is typed here.
        emit(Array(Self.clearScreen.utf8)[...])

        var retried = false
        while true {
            var lease: SSHLease?
            do {
                let acquired = try await pool.acquire(connection, authentication: authentication, purpose: .quickAction) { [weak self] challenge in
                    await self?.askToTrust(challenge) ?? false
                }
                lease = acquired
                keep(acquired)
                // Stopped while connecting.
                guard !Task.isCancelled, isCurrent() else {
                    set(.stopped)
                    return
                }
                set(.running)

                // Wait (briefly) for the sheet to lay out, so the command sees its real width.
                for _ in 0..<40 where !hasViewSize {
                    try await Task.sleep(for: .milliseconds(25))
                }
                let requestedSize = (columns, rows)
                let shell = try await ShellChannel.open(on: acquired.client, columns: columns, rows: rows)
                guard !Task.isCancelled, isCurrent() else {
                    shell.close()
                    return
                }
                self.shell = shell
                shell.onOutput = { [weak self] bytes in
                    self?.shellPrinted(bytes, token: token)
                }
                shell.onClose = { [weak self] exitCode, error in
                    self?.shellEnded(exitCode: exitCode, error: error, token: token)
                }
                // The sheet may have resized while the shell opened.
                if requestedSize != (columns, rows) {
                    shell.resize(columns: columns, rows: rows)
                }
                typeCommand(into: shell, token: token)
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else {
                    set(.stopped)
                    return
                }
                // The shared connection died unnoticed (e.g. after a network
                // change): try once more on a new one.
                if !retried, let lease, !lease.client.isConnected {
                    retried = true
                    heldLease?.release()
                    heldLease = nil
                    set(.connecting)
                    continue
                }
                if case SSHClientError.allAuthenticationOptionsFailed = error {
                    signInWasRefused = true
                }
                set(.failed(SSHSession.describe(error)))
                return
            }
        }
    }

    /// Types the command once the shell has settled at its prompt (its output
    /// has gone quiet), so the screen so far is the banner and prompt alone.
    private func typeCommand(into shell: ShellChannel, token: UUID) {
        let line = parser.script.typedLine(for: snippet.command, answeringPasswords: answersPasswords)
        typingTask = Task { [weak self] in
            let start = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, self.currentToken == token else { return }
                let quiet = self.lastShellOutputAt.map { Date().timeIntervalSince($0) > 0.15 } ?? false
                // Some shells print nothing at all; don't wait long.
                if quiet || Date().timeIntervalSince(start) > 2.5 {
                    break
                }
            }
            guard !Task.isCancelled, let self, self.currentToken == token else { return }
            self.typingTask = nil
            self.parser.commandTyped()
            try? await shell.write(Array(line.utf8))
        }
    }

    private func shellPrinted(_ bytes: [UInt8], token: UUID) {
        guard currentToken == token else { return }
        lastShellOutputAt = Date()
        let promptsBefore = parser.passwordPrompts
        show(parser.feed(bytes))
        if parser.passwordPrompts > promptsBefore {
            onPasswordPrompt?(parser.passwordPrompts)
        }
        if state == .running, let exitCode = parser.exitCode {
            state = .finished(exitCode: exitCode)
            emit(Array(Self.hideCursor.utf8)[...])
        }
    }

    private func shellEnded(exitCode: Int?, error: Error?, token: UUID) {
        guard currentToken == token else { return }
        shell = nil
        typingTask?.cancel()
        typingTask = nil
        show(parser.finish())
        emit(Array(Self.hideCursor.utf8)[...])
        guard isRunning else { return }
        if let exitCode = parser.exitCode ?? exitCode {
            state = .finished(exitCode: exitCode)
        } else if let error {
            state = .failed(SSHSession.describe(error))
        } else {
            state = .finished(exitCode: 0)
        }
    }

    /// Holds on to the run's connection until `close()` or a hand-off, letting go of the previous one.
    private func keep(_ lease: SSHLease) {
        guard !isClosed else {
            lease.release()
            return
        }
        if heldLease !== lease {
            heldLease?.release()
        }
        heldLease = lease
    }

    // MARK: - Terminal

    /// The sheet's terminal changed size: tell a command that's running.
    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        hasViewSize = true
        guard columns != self.columns || rows != self.rows else { return }
        self.columns = columns
        self.rows = rows
        shell?.resize(columns: columns, rows: rows)
    }

    /// Answers the password prompt `sudo` is waiting at. Its terminal doesn't
    /// echo what's typed then, so the password isn't in the output.
    func typePassword(_ password: String) {
        guard let shell, parser.phase == .output else { return }
        let line = Array(password.utf8) + [0x0D]
        Task { try? await shell.write(line) }
    }

    /// Replies the terminal view sends on its own (to programs asking about the terminal).
    func send(_ bytes: [UInt8]) {
        guard let shell, parser.phase == .output else { return }
        Task { try? await shell.write(bytes) }
    }

    private func show(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        emit(bytes[...])
        let text = Self.strippingEscapes(String(decoding: bytes, as: UTF8.self))
        printed.append(text)
        if !hasOutput, text.contains(where: { !$0.isWhitespace }) {
            hasOutput = true
        }
    }

    private func emit(_ bytes: ArraySlice<UInt8>) {
        if let onOutput {
            onOutput(bytes)
        } else {
            pendingOutput.append(contentsOf: bytes)
            if pendingOutput.count > Self.maxPendingOutput {
                pendingOutput.removeFirst(pendingOutput.count - Self.maxPendingOutput)
            }
        }
    }

    /// Resets the screen and scrollback, and hides the cursor.
    private static let clearScreen = "\u{1B}c\u{1B}[?25l"
    private static let hideCursor = "\u{1B}[?25l"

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
    /// Used by Shortcuts, which shows plain text and so runs without a terminal.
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

/// A quick action's shell, at its prompt after the command, on its way to a
/// terminal session (see `SSHSession.adopt`).
struct QuickActionHandoff {
    let shell: ShellChannel
    let lease: SSHLease
    /// What the terminal shows first: the banner and prompt, the command, its
    /// output, and the prompt after it.
    let screen: [UInt8]
    let columns: Int
    let rows: Int

    /// Closes the shell and lets go of the connection, when nothing takes it.
    func discard() {
        shell.close()
        lease.release()
    }
}

/// What a command printed, for Copy: the latest `QuickActionRun.maxOutput`
/// characters. A chatty command sends a lot of small pieces, and characters
/// can only be counted by going through all of them, so the size is checked
/// in bytes (which a string knows already) and it's only trimmed once it's
/// twice the limit. Adding a piece costs the same however much came before.
nonisolated struct CommandOutput: Sendable {
    private var kept = ""

    var text: String { String(kept.suffix(QuickActionRun.maxOutput)) }

    mutating func append(_ piece: String) {
        kept += piece
        if kept.utf8.count > 2 * QuickActionRun.maxOutput {
            kept = String(kept.suffix(QuickActionRun.maxOutput))
        }
    }
}
