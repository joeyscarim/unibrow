import Foundation
import Citadel
import NIOCore
import NIOSSH

/// One shell in a terminal (PTY) on an SSH connection, kept open until it ends
/// or `close()`. A quick action runs in one, and Open in Terminal hands it to
/// the terminal session, which carries on in the same shell.
@MainActor
final class ShellChannel {
    /// What the shell prints.
    var onOutput: (([UInt8]) -> Void)?
    /// Called once when the shell ends by itself: its exit code, or the error
    /// that ended it. Not called after `close()`.
    var onClose: ((_ exitCode: Int?, _ error: Error?) -> Void)?

    private(set) var isOpen = false
    private var stdin: TTYStdinWriter?
    private var task: Task<Void, Never>?

    private init() {}

    /// Opens a shell in a terminal of this size. Returns once it's open.
    static func open(on client: SSHClient, columns: Int, rows: Int) async throws -> ShellChannel {
        let shell = ShellChannel()
        try await shell.start(client, columns: columns, rows: rows)
        return shell
    }

    func write(_ bytes: [UInt8]) async throws {
        guard let stdin else { return }
        try await stdin.write(ByteBuffer(bytes: bytes))
    }

    func resize(columns: Int, rows: Int) {
        guard let stdin, columns > 0, rows > 0 else { return }
        Task { try? await stdin.changeSize(cols: columns, rows: rows, pixelWidth: 0, pixelHeight: 0) }
    }

    /// Closes the channel, which hangs up the shell and whatever it's running.
    func close() {
        onOutput = nil
        onClose = nil
        isOpen = false
        stdin = nil
        task?.cancel()
        task = nil
    }

    // MARK: - Channel

    private final class Opening {
        var continuation: CheckedContinuation<Void, Error>?

        func resume(throwing error: Error? = nil) {
            if let error {
                continuation?.resume(throwing: error)
            } else {
                continuation?.resume()
            }
            continuation = nil
        }
    }

    private func start(_ client: SSHClient, columns: Int, rows: Int) async throws {
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: columns,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )
        let opening = Opening()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                opening.continuation = continuation
                task = Task {
                    var exitCode: Int?
                    do {
                        try await client.withPTY(request) { inbound, outbound in
                            guard !Task.isCancelled else { return }
                            self.stdin = outbound
                            self.isOpen = true
                            opening.resume()
                            do {
                                for try await chunk in inbound {
                                    switch chunk {
                                    case .stdout(let buffer), .stderr(let buffer):
                                        self.onOutput?(Array(buffer.readableBytesView))
                                    }
                                }
                                exitCode = 0
                            } catch let failure as SSHClient.CommandFailed {
                                exitCode = failure.exitCode
                            }
                        }
                        opening.resume(throwing: CancellationError())
                        self.ended(exitCode: exitCode, error: nil)
                    } catch {
                        opening.resume(throwing: error)
                        // Closing a channel the server already closed throws;
                        // the shell had ended normally.
                        self.ended(exitCode: exitCode, error: exitCode == nil ? error : nil)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.close() }
        }
    }

    private func ended(exitCode: Int?, error: Error?) {
        guard isOpen else { return }
        isOpen = false
        stdin = nil
        task = nil
        let onClose = onClose
        self.onClose = nil
        onOutput = nil
        onClose?(exitCode, error)
    }
}
