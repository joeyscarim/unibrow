import Citadel
import Foundation

/// How to open a new connection to one place: a share, a machine over SFTP, or
/// a folder on this device.
///
/// Transfers each open their own connection through one of these rather than
/// borrowing a window's, so closing the window (or browsing somewhere else in
/// it) never stops a transfer, and trying again after a failure starts from a
/// fresh connection.
nonisolated struct PlaceConnector: Sendable {
    /// The same for every connector to the same place, so two transfers into
    /// one folder can be told apart from two into different places.
    let key: String
    /// What to call the place in the Transfers list, e.g. "nas" or "Downloads".
    let name: String
    let open: @MainActor @Sendable () async throws -> any RemoteFileSystem
}

extension PlaceConnector {
    /// A folder on this device. Paths start at the folder: "/a.txt" is a file
    /// directly in it.
    static func localFolder(_ url: URL, name: String? = nil) -> PlaceConnector {
        PlaceConnector(key: "local|" + url.standardizedFileURL.path, name: name ?? url.lastPathComponent) {
            LocalFileSystem(rootURL: url)
        }
    }

    /// One share on a machine.
    static func share(_ saved: SavedConnection, password: String, machineName: String) -> PlaceConnector {
        PlaceConnector(key: "smb|" + saved.id.uuidString, name: machineName) {
            try await PlaceConnection.openShare(saved, password: password).fileSystem
        }
    }

    /// A machine over SFTP, on its shared SSH connection.
    static func sftp(_ connection: SavedSSHConnection, password: String, pool: SSHConnectionPool) -> PlaceConnector {
        PlaceConnector(key: "sftp|" + connection.id.uuidString, name: connection.name) {
            try await PlaceConnection.openSFTPForTransfer(connection, password: password, pool: pool)
        }
    }
}

/// Opens connections to a machine's places.
@MainActor
enum PlaceConnection {
    /// Connects to a share, at the first of the machine's addresses that
    /// answers. Returns the address used too.
    static func openShare(_ saved: SavedConnection, password: String) async throws -> (fileSystem: SMBFileSystem, host: String) {
        let hosts = saved.candidateHosts
        let host = await ReachableAddress.pick(from: hosts, port: MachineStatusStore.smbPort)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "smb://", with: "")
        let share = saved.share.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !host.isEmpty, let serverURL = URL(string: "smb://\(host)") else {
            throw SMBStoreError.invalidServerURL
        }
        guard !share.isEmpty else {
            throw SMBStoreError.emptyShare
        }

        let credential = URLCredential(
            user: saved.username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            persistence: .forSession
        )
        do {
            let fileSystem = try await SMBFileSystem.connect(
                serverURL: serverURL,
                credential: credential,
                share: share,
                encrypted: saved.useEncryption
            )
            return (fileSystem, host)
        } catch {
            // Check every address again next time.
            ReachableAddress.forget(hosts, port: MachineStatusStore.smbPort)
            throw error
        }
    }

    /// Opens SFTP for a window to browse with: a channel on the machine's
    /// shared SSH connection. `askToTrust` shows the server's key to the
    /// person when it's new or has changed. Returns the home folder and the
    /// address used too.
    static func openSFTPForBrowsing(
        _ connection: SavedSSHConnection,
        password: String,
        pool: SSHConnectionPool,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) async throws -> (fileSystem: SFTPFileSystem, home: String, host: String?) {
        let username = connection.username
        let (lease, sftp) = try await pool.acquire(
            connection,
            authentication: { .passwordBased(username: username, password: password) },
            purpose: .files,
            askToTrust: askToTrust,
            open: { try await $0.openSFTP() }
        )
        let host = lease.host
        let fileSystem = SFTPFileSystem(sftp: sftp) {
            try? await sftp.close()
            await MainActor.run { lease.release() }
        }
        let home = (try? await fileSystem.homePath()) ?? "/"
        return (fileSystem, home, host)
    }

    /// Opens SFTP for a transfer: its own channel on the machine's shared SSH
    /// connection, reading further ahead than browsing does.
    ///
    /// A transfer has no window to show a fingerprint in, so a server key
    /// that's new or has changed is refused here. The machine's key was
    /// trusted when a window first connected to it.
    static func openSFTPForTransfer(
        _ connection: SavedSSHConnection,
        password: String,
        pool: SSHConnectionPool
    ) async throws -> SFTPFileSystem {
        let username = connection.username
        return try await openSFTPForTransfer(
            connection,
            authentication: { .passwordBased(username: username, password: password) },
            pool: pool
        )
    }

    /// The same, signing in however `authentication` says.
    static func openSFTPForTransfer(
        _ connection: SavedSSHConnection,
        authentication: @escaping () -> SSHAuthenticationMethod,
        pool: SSHConnectionPool
    ) async throws -> SFTPFileSystem {
        let (lease, sftp) = try await pool.acquire(
            connection,
            authentication: authentication,
            purpose: .transfers,
            askToTrust: { _ in false },
            open: { try await $0.openSFTP() }
        )
        return SFTPFileSystem(sftp: sftp, piecesInFlight: SFTPFileSystem.transferPiecesInFlight) {
            try? await sftp.close()
            await MainActor.run { lease.release() }
        }
    }
}
