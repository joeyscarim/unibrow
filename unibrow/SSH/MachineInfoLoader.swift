import Foundation
import Combine
import Citadel
import NIOCore

/// Reads a machine's `MachineInfo` over its shared SSH connection, for the
/// Get Info sheet. The script runs with `sh`, so it works whatever the login
/// shell is. The connection is let go as soon as the script finishes; the
/// pool keeps it open a little while, so Refresh doesn't log in again.
@MainActor
final class MachineInfoLoader: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let machineName: String
    let connection: SavedSSHConnection

    @Published private(set) var state: State = .loading
    /// The last info read. Kept while refreshing, so the sheet doesn't go blank.
    @Published private(set) var info: MachineInfo?
    @Published private(set) var updated: Date?
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?

    private let password: String
    private let pool: SSHConnectionPool
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    private var task: Task<Void, Never>?

    /// Most of what the script prints is `vm_stat` and `df`; this is plenty.
    private static let maxOutput = 256 * 1024

    init(machineName: String, connection: SavedSSHConnection, password: String, pool: SSHConnectionPool) {
        self.machineName = machineName
        self.connection = connection
        self.password = password
        self.pool = pool
    }

    #if DEBUG
    /// Shows `info` without connecting, for previews.
    private var previewInfo: MachineInfo?

    static func preview(_ info: MachineInfo) -> MachineInfoLoader {
        let loader = MachineInfoLoader(
            machineName: "Preview",
            connection: SavedSSHConnection(id: UUID(), name: "Preview", host: "preview.local", port: 22, username: "preview"),
            password: "",
            pool: SSHConnectionPool()
        )
        loader.previewInfo = info
        return loader
    }
    #endif

    var isLoading: Bool { state == .loading }

    /// Reads the info (again), stopping a read that's still going.
    func load() {
        #if DEBUG
        if let previewInfo {
            info = previewInfo
            updated = .now
            state = .loaded
            return
        }
        #endif
        task?.cancel()
        state = .loading
        task = Task { await read() }
    }

    /// For pull to refresh: reads again and waits until it's done.
    func refresh() async {
        load()
        await task?.value
    }

    func cancel() {
        task?.cancel()
        task = nil
        resolveHostKey(trusted: false)
    }

    private func read() async {
        let command = DirectTransferScripts.shellCommand(MachineInfo.script)
        var retried = false
        while true {
            var lease: SSHLease?
            var receivedAny = false
            do {
                let acquired = try await pool.acquire(connection, password: password, purpose: .machineInfo) { [weak self] challenge in
                    await self?.askToTrust(challenge) ?? false
                }
                lease = acquired
                var output = ""
                do {
                    try await acquired.client.withExec(command) { inbound, _ in
                        for try await chunk in inbound {
                            receivedAny = true
                            // Errors are hidden by the script; only stdout matters.
                            if case .stdout(let buffer) = chunk, output.utf8.count < Self.maxOutput {
                                output += String(buffer: buffer)
                            }
                        }
                    }
                } catch {
                    // Citadel reports a channel the server already closed as an
                    // error; whatever arrived is still worth reading.
                    guard receivedAny else { throw error }
                }
                acquired.release()
                lease = nil
                guard !Task.isCancelled else { return }

                if let info = MachineInfo.parse(output) {
                    self.info = info
                    updated = .now
                    state = .loaded
                } else {
                    state = .failed("Couldn't read this machine's info.\n\nIt needs a Linux, macOS or other Unix system with a standard shell.")
                }
                return
            } catch {
                lease?.release()
                guard !Task.isCancelled else { return }
                // The shared connection died unnoticed (e.g. after a network
                // change): try once more on a new one.
                if !retried, !receivedAny, let lease, !lease.client.isConnected {
                    retried = true
                    continue
                }
                state = .failed(SSHSession.describe(error))
                return
            }
        }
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
