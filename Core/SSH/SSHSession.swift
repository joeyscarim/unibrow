import Foundation
import Combine
import Citadel
import NIOCore
import NIOSSH

/// One interactive shell (PTY) on an SSH server. The terminal view feeds keystrokes in via `send`
/// and receives server output through `onOutput`. The shell is a channel on the machine's shared
/// connection (`SSHConnectionPool`), alongside Files and Send To.
@MainActor
final class SSHSession: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected
        /// `message` is nil for a normal exit (e.g. the user typed `exit`).
        case closed(message: String?)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?
    /// Whether the last try ended because the server turned the sign-in down,
    /// so another password may be all it needs. Set before `state` says closed.
    private(set) var signInWasRefused = false

    let connection: SavedSSHConnection
    private let authentication: () -> SSHAuthenticationMethod
    private let pool: SSHConnectionPool

    /// Set by the terminal view. Output that arrives before it's attached is buffered.
    var onOutput: ((ArraySlice<UInt8>) -> Void)? {
        didSet { flushPendingOutput() }
    }

    private var pendingOutput: [UInt8] = []
    /// When output last arrived, to tell when the shell has settled at its prompt.
    private var lastOutputAt: Date?
    /// Input waiting for the shell to be ready (see `sendWhenReady`).
    private var queuedInput: [[UInt8]] = []
    private var queuedInputTask: Task<Void, Never>?
    private var columns = 80
    private var rows = 24
    /// Whether the terminal view has reported its real size yet. Until then
    /// `columns` and `rows` are just a guess.
    private var hasViewSize = false

    private var lease: SSHLease?
    private var stdin: TTYStdinWriter?
    /// A quick action's shell this session carried on in (see `adopt`).
    private var adoptedShell: ShellChannel?
    private var inputContinuation: AsyncStream<[UInt8]>.Continuation?
    private var sessionTask: Task<Void, Never>?
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    /// Identifies the current connection attempt so a stale one (e.g. after a quick
    /// disconnect → reconnect) can't clobber the new session's state when it winds down.
    private var currentRunID: UUID?

    /// Signs in with this password.
    convenience init(connection: SavedSSHConnection, password: String, pool: SSHConnectionPool) {
        let username = connection.username
        self.init(connection: connection, pool: pool) {
            .passwordBased(username: username, password: password)
        }
    }

    /// Signs in the way `authentication` says, asked each time it connects:
    /// the Mac's terminal window, where a password typed after a refusal is
    /// the one the next try uses, and a server started to test against,
    /// which takes a key.
    init(connection: SavedSSHConnection, pool: SSHConnectionPool, authentication: @escaping () -> SSHAuthenticationMethod) {
        self.connection = connection
        self.authentication = authentication
        self.pool = pool
    }

    // MARK: - Lifecycle

    func connect() {
        switch state {
        case .connecting, .connected:
            return
        case .idle, .closed:
            break
        }

        state = .connecting
        signInWasRefused = false
        pendingOutput.removeAll()
        lastOutputAt = nil

        // Keystrokes go through one stream so they're written to the channel strictly in order.
        let (input, continuation) = AsyncStream<[UInt8]>.makeStream()
        inputContinuation = continuation

        let runID = UUID()
        currentRunID = runID
        sessionTask = Task { [weak self] in
            await self?.run(input: input, runID: runID)
        }
    }

    func disconnect() {
        currentRunID = nil
        resolveHostKey(trusted: false)
        inputContinuation?.finish()
        inputContinuation = nil
        // Cancelling ends the shell's output stream, which closes its channel;
        // the shared connection stays up for anything else using it.
        sessionTask?.cancel()
        sessionTask = nil
        queuedInputTask?.cancel()
        queuedInputTask = nil
        queuedInput.removeAll()
        stdin = nil
        adoptedShell?.close()
        adoptedShell = nil
        lease?.release()
        lease = nil

        if state == .connecting || state == .connected {
            state = .closed(message: nil)
        }
    }

    /// Carries on in the shell a quick action ran in: the screen starts with the
    /// command and its output, at the prompt after it. Returns false (and takes
    /// nothing) if this session already has a shell.
    func adopt(_ handoff: QuickActionHandoff) -> Bool {
        switch state {
        case .connecting, .connected:
            return false
        case .idle, .closed:
            break
        }
        guard handoff.shell.isOpen else { return false }

        let runID = UUID()
        currentRunID = runID
        state = .connected
        lease = handoff.lease
        adoptedShell = handoff.shell
        columns = handoff.columns
        rows = handoff.rows
        lastOutputAt = Date()
        pendingOutput = handoff.screen

        let shell = handoff.shell
        shell.onOutput = { [weak self] bytes in
            self?.receive(bytes)
        }
        shell.onClose = { [weak self] _, error in
            self?.finish(message: error.map(Self.describe), runID: runID)
        }

        // Keystrokes go through one stream so they're written to the channel strictly in order.
        let (input, continuation) = AsyncStream<[UInt8]>.makeStream()
        inputContinuation = continuation
        sessionTask = Task {
            for await bytes in input {
                try? await shell.write(bytes)
            }
        }
        flushPendingOutput()
        return true
    }

    // MARK: - Terminal I/O

    func send(_ bytes: [UInt8]) {
        inputContinuation?.yield(bytes)
    }

    /// Sends `bytes` once the shell is connected and has printed its prompt
    /// (output has gone quiet), e.g. a type-only quick action from the Terminal
    /// tab. Right away if the session is already sitting at a prompt. Dropped
    /// if the session closes first.
    func sendWhenReady(_ bytes: [UInt8]) {
        queuedInput.append(bytes)
        guard queuedInputTask == nil else { return }
        queuedInputTask = Task { [weak self] in
            let start = Date()
            while !Task.isCancelled {
                guard let self else { return }
                if case .closed = self.state { break }
                if self.state == .connected {
                    let quiet = self.lastOutputAt.map { Date().timeIntervalSince($0) > 0.4 } ?? false
                    // Some shells print nothing at all; don't wait forever.
                    if quiet || Date().timeIntervalSince(start) > 8 {
                        self.queuedInput.forEach(self.send)
                        break
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.queuedInput.removeAll()
            self?.queuedInputTask = nil
        }
    }

    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        hasViewSize = true
        guard columns != self.columns || rows != self.rows else { return }
        self.columns = columns
        self.rows = rows

        if let stdin {
            Task { try? await stdin.changeSize(cols: columns, rows: rows, pixelWidth: 0, pixelHeight: 0) }
        } else {
            adoptedShell?.resize(columns: columns, rows: rows)
        }
    }

    /// Another claim on this machine's connection, for a channel beside the
    /// shell (the touchpad's). Never asks about the host key: the shell's
    /// sign-in already settled it.
    func acquireLease(purpose: SSHConnectionPool.Purpose) async throws -> SSHLease {
        try await pool.acquire(connection, authentication: authentication, purpose: purpose) { _ in false }
    }

    // MARK: - Host key approval

    func resolveHostKey(trusted: Bool) {
        pendingHostKey = nil
        hostKeyContinuation?.resume(returning: trusted)
        hostKeyContinuation = nil
    }

    private func askToTrust(_ challenge: SSHHostKeyChallenge) async -> Bool {
        // Only one outstanding prompt; a stale one is treated as rejected.
        resolveHostKey(trusted: false)
        return await withCheckedContinuation { continuation in
            hostKeyContinuation = continuation
            pendingHostKey = challenge
        }
    }

    // MARK: - Session

    private func run(input: AsyncStream<[UInt8]>, runID: UUID, isRetry: Bool = false) async {
        var opened = false
        var shellEnded = false
        var lease: SSHLease?
        do {
            let acquired = try await pool.acquire(connection, authentication: authentication, purpose: .terminal) { [weak self] challenge in
                await self?.askToTrust(challenge) ?? false
            }

            lease = acquired

            guard !Task.isCancelled, runID == currentRunID else {
                acquired.release()
                return
            }

            self.lease = acquired
            state = .connected

            // Open the shell at the screen's real width. Started at the 80-column
            // guess, zsh pads its "%" end-of-line mark to 80 columns, which wraps
            // on a phone and leaves a stray "%" line above the first prompt.
            for _ in 0..<40 where !hasViewSize {
                try await Task.sleep(for: .milliseconds(25))
            }

            let request = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true,
                term: "xterm-256color",
                terminalCharacterWidth: columns,
                terminalRowHeight: rows,
                terminalPixelWidth: 0,
                terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])
            )
            let requestedSize = (columns, rows)

            try await acquired.client.withPTY(request) { inbound, outbound in
                guard runID == self.currentRunID else { return }
                opened = true
                self.attach(stdin: outbound, requestedSize: requestedSize)

                let writer = Task {
                    for await bytes in input {
                        try await outbound.write(ByteBuffer(bytes: bytes))
                    }
                }
                defer { writer.cancel() }

                do {
                    for try await chunk in inbound {
                        switch chunk {
                        case .stdout(let buffer), .stderr(let buffer):
                            self.receive(Array(buffer.readableBytesView))
                        }
                    }
                } catch is SSHClient.CommandFailed {
                    // The shell's own exit code, when it isn't 0: after
                    // `exit`, that's the code of the last command run in it.
                }
                shellEnded = true
            }

            finish(message: nil, runID: runID)
        } catch {
            // Closing a channel the server already closed throws, and it has
            // closed it when the shell ended by itself (`exit`, say). That's
            // an ordinary end, not a failure to connect.
            if shellEnded {
                finish(message: nil, runID: runID)
                return
            }
            // The shared connection died without anyone noticing yet (e.g. the
            // phone changed networks): try once more on a new one.
            if !opened, !isRetry, !Task.isCancelled, runID == currentRunID,
               let lease, !lease.client.isConnected {
                lease.release()
                self.lease = nil
                state = .connecting
                await run(input: input, runID: runID, isRetry: true)
                return
            }
            if runID == currentRunID, !Task.isCancelled, case SSHClientError.allAuthenticationOptionsFailed = error {
                signInWasRefused = true
            }
            finish(message: Task.isCancelled ? nil : Self.describe(error), runID: runID)
        }
    }

    private func attach(stdin: TTYStdinWriter, requestedSize: (Int, Int)) {
        self.stdin = stdin
        // The view may have laid out (and resized) while we were authenticating.
        if requestedSize != (columns, rows) {
            let (columns, rows) = (columns, rows)
            Task { try? await stdin.changeSize(cols: columns, rows: rows, pixelWidth: 0, pixelHeight: 0) }
        }
    }

    private func receive(_ bytes: [UInt8]) {
        lastOutputAt = Date()
        if let onOutput {
            onOutput(bytes[...])
        } else {
            pendingOutput.append(contentsOf: bytes)
        }
    }

    private func flushPendingOutput() {
        guard let onOutput, !pendingOutput.isEmpty else { return }
        onOutput(pendingOutput[...])
        pendingOutput.removeAll()
    }

    private func finish(message: String?, runID: UUID) {
        guard runID == currentRunID else { return }
        currentRunID = nil
        stdin = nil
        inputContinuation?.finish()
        inputContinuation = nil
        sessionTask = nil
        resolveHostKey(trusted: false)
        adoptedShell?.close()
        adoptedShell = nil
        lease?.release()
        lease = nil

        if state != .idle {
            state = .closed(message: message)
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SSHClientError.allAuthenticationOptionsFailed:
            return "Authentication failed. Check the username and password."
        case SSHClientError.unsupportedPasswordAuthentication:
            return "This server doesn't accept password authentication."
        case is SSHHostKeyRejectedError:
            return "Connection cancelled: the server's host key was not trusted."
        case is InvalidHostKey:
            return "The server's host key was rejected."
        case ChannelError.connectTimeout:
            return "Timed out connecting to the server."
        default:
            if let localized = (error as? LocalizedError)?.errorDescription {
                return localized
            }
            return "Couldn't connect to the server. Check the host, port, and that SSH is enabled.\n\n\(String(describing: error))"
        }
    }
}
