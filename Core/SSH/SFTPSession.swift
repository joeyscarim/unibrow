import Foundation
import Combine
import Citadel
import NIOCore

/// SFTP (file access over SSH) on a machine, for Files and Send To. It's a
/// channel on the machine's shared connection (`SSHConnectionPool`), so it
/// shares the terminal's login. Uses the same host-key trust flow.
@MainActor
final class SFTPSession: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?
    /// The folder SFTP starts in, usually the user's home folder.
    @Published private(set) var homePath = "/"

    let connection: SavedSSHConnection
    private let pool: SSHConnectionPool
    private let purpose: SSHConnectionPool.Purpose

    private var lease: SSHLease?

    /// The address it's connected at, once connected.
    var host: String? {
        lease?.host
    }
    private(set) var sftp: SFTPClient?
    /// The same connection for browsing, shared with the Files code.
    private(set) var fileSystem: SFTPFileSystem?
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    /// The connection attempt in progress. The session owns it rather than the
    /// screen, so a view update or leaving the screen can't strand it halfway.
    private var connectTask: Task<Void, Never>?

    init(connection: SavedSSHConnection, pool: SSHConnectionPool, purpose: SSHConnectionPool.Purpose) {
        self.connection = connection
        self.pool = pool
        self.purpose = purpose
    }

    // MARK: - Connection

    /// Starts connecting unless already connecting or connected.
    func connect(password: String) {
        guard state != .connecting, state != .connected else { return }
        state = .connecting
        connectTask = Task { await performConnect(password: password) }
    }

    private func performConnect(password: String) async {
        var lease: SSHLease?
        do {
            let username = connection.username
            let (acquired, sftp) = try await pool.acquire(
                connection,
                authentication: { .passwordBased(username: username, password: password) },
                purpose: purpose,
                askToTrust: { [weak self] challenge in await self?.askToTrust(challenge) ?? false },
                open: { try await $0.openSFTP() }
            )
            lease = acquired
            let home = (try? await sftp.getRealPath(atPath: ".")) ?? "/"

            // Cancelled only by `disconnect`, which has already reset the state.
            guard !Task.isCancelled else {
                try? await sftp.close()
                acquired.release()
                return
            }

            self.lease = acquired
            self.sftp = sftp
            self.fileSystem = SFTPFileSystem(sftp: sftp)
            homePath = home
            state = .connected
        } catch {
            lease?.release()
            guard !Task.isCancelled else { return }
            state = .failed(SSHSession.describe(error))
        }
        connectTask = nil
    }

    func disconnect() {
        connectTask?.cancel()
        connectTask = nil
        resolveHostKey(trusted: false)
        let sftp = sftp
        let fileSystem = fileSystem
        self.sftp = nil
        self.fileSystem = nil
        // Closes only this SFTP channel; the shared connection stays up for
        // anything else using it.
        lease?.release()
        lease = nil
        state = .idle
        Task {
            await fileSystem?.close()
            try? await sftp?.close()
        }
    }

    // MARK: - Files

    func list(_ path: String, hidingHiddenFiles: Bool) async throws -> [RemoteFileEntry] {
        guard let fileSystem else { throw SFTPSessionError.notConnected }
        return try await fileSystem.contentsOfDirectory(at: path)
            .filter { !hidingHiddenFiles || !$0.name.hasPrefix(".") }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func exists(_ path: String) async -> Bool {
        guard let sftp else { return false }
        return (try? await sftp.getAttributes(at: path)) != nil
    }

    /// A file's size, or nil if it isn't there.
    func fileSize(_ path: String) async -> Int64? {
        guard let sftp, let size = try? await sftp.getAttributes(at: path).size else { return nil }
        return Int64(clamping: size)
    }

    /// Deletes a file, ignoring a missing one.
    func removeIfPresent(_ path: String) async {
        try? await sftp?.remove(at: path)
    }

    /// Runs a shell script on the machine over the same connection (through
    /// `sh`, whatever the login shell is) and returns what it printed.
    func run(_ script: String) async throws -> String {
        guard let lease else { throw SFTPSessionError.notConnected }
        let output = try await lease.client.executeCommand(DirectTransferScripts.shellCommand(script))
        return String(buffer: output)
    }

    func makeDirectory(_ path: String) async throws {
        try await requireSFTP().createDirectory(atPath: path)
    }

    /// A free name in `folder` for `name`, e.g. "photo 2.jpg" if "photo.jpg" is taken.
    /// A folder's name has no extension: "Photos.2024" becomes "Photos.2024 2".
    func availableName(for name: String, in folder: String, isFolder: Bool = false) async -> String {
        let base = isFolder ? name : (name as NSString).deletingPathExtension
        let ext = isFolder ? "" : (name as NSString).pathExtension
        for number in 2...999 {
            let candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            if await !exists(Self.join(folder, candidate)) {
                return candidate
            }
        }
        return "\(base) \(UUID().uuidString.prefix(6))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    func requireSFTP() throws -> SFTPClient {
        guard let sftp else { throw SFTPSessionError.notConnected }
        return sftp
    }

    static func join(_ folder: String, _ name: String) -> String {
        SFTPFileSystem.join(folder, name)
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

enum SFTPSessionError: LocalizedError {
    case notConnected

    var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected to the server."
        }
    }
}
