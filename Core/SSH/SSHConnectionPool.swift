import Combine
import Foundation
import Citadel
import NIOCore

/// One SSH connection per machine, shared by everything that needs it:
/// terminal shells, Files over SFTP and Send To. Each opens its own channel on
/// the shared connection, so a machine has one login however many screens
/// use it.
///
/// Users take a `SSHLease` and release it when done. The connection closes a
/// short while after the last lease is released, so going back and opening
/// the machine again doesn't log in again. If it drops, the next lease
/// connects again, and everything opened after that shares the new connection.
@MainActor
final class SSHConnectionPool: ObservableObject {
    /// What a lease is for, shown in Settings → Machines.
    enum Purpose: String, CaseIterable {
        case terminal = "Terminal"
        case files = "Files"
        case sendTo = "Copy To"
        case transfers = "Transfers"
        case quickAction = "Quick Actions"
        case machineInfo = "Machine Info"
        case touchpad = "Touchpad"
    }

    /// How long a connection stays open with no users.
    let idleTimeout: Duration

    /// What's using each machine's connection right now, for Settings → Machines.
    @Published private(set) var activity: [UUID: [Purpose: Int]] = [:]

    private var connections: [UUID: PooledSSHConnection] = [:]

    init(idleTimeout: Duration = .seconds(20)) {
        self.idleTimeout = idleTimeout
    }

    /// The shared connection to this machine, connecting first if needed.
    /// `askToTrust` is used if this call is the one that connects and the
    /// server's key is new or changed.
    func acquire(
        _ connection: SavedSSHConnection,
        authentication: @escaping () -> SSHAuthenticationMethod,
        purpose: Purpose,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) async throws -> SSHLease {
        let pooled = pooledConnection(for: connection)
        let client = try await pooled.use(authentication: authentication, askToTrust: askToTrust)
        let lease = SSHLease(client: client, purpose: purpose, connection: pooled, pool: self)
        activity[connection.id, default: [:]][purpose, default: 0] += 1
        return lease
    }

    /// Convenience for password logins.
    func acquire(
        _ connection: SavedSSHConnection,
        password: String,
        purpose: Purpose,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) async throws -> SSHLease {
        let username = connection.username
        return try await acquire(
            connection,
            authentication: { .passwordBased(username: username, password: password) },
            purpose: purpose,
            askToTrust: askToTrust
        )
    }

    /// Acquires the shared connection and opens a channel on it with `open`.
    /// If the shared connection turns out to have died without anyone noticing
    /// yet (common after the phone changes networks), tries once more on a new
    /// connection.
    func acquire<Channel>(
        _ connection: SavedSSHConnection,
        authentication: @escaping () -> SSHAuthenticationMethod,
        purpose: Purpose,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool,
        open: (SSHClient) async throws -> Channel
    ) async throws -> (SSHLease, Channel) {
        var attempt = 0
        while true {
            let lease = try await acquire(connection, authentication: authentication, purpose: purpose, askToTrust: askToTrust)
            do {
                return (lease, try await open(lease.client))
            } catch {
                lease.release()
                attempt += 1
                guard attempt < 2, !lease.client.isConnected, !Task.isCancelled else { throw error }
            }
        }
    }

    /// Whether this machine has an open connection.
    func isConnected(_ machineID: UUID) -> Bool {
        connections[machineID]?.isConnected ?? false
    }

    /// Number of separate SSH connections currently open (for tests).
    var openConnectionCount: Int {
        connections.values.filter(\.isConnected).count
    }

    fileprivate func released(_ lease: SSHLease) {
        let id = lease.connection.machineID
        var counts = activity[id] ?? [:]
        counts[lease.purpose, default: 1] -= 1
        if counts[lease.purpose] ?? 0 <= 0 { counts[lease.purpose] = nil }
        activity[id] = counts.isEmpty ? nil : counts
        lease.connection.release(idleTimeout: idleTimeout)
    }

    /// The current connection for the machine, or a new one if there's none or
    /// the address or login changed. A replaced connection closes once its
    /// users are done.
    private func pooledConnection(for connection: SavedSSHConnection) -> PooledSSHConnection {
        let signature = PooledSSHConnection.signature(of: connection)
        if let existing = connections[connection.id], existing.signature == signature, !existing.isClosed {
            return existing
        }
        connections[connection.id]?.retire(idleTimeout: idleTimeout)
        let pooled = PooledSSHConnection(connection: connection, signature: signature) { [weak self] in
            self?.objectWillChange.send()
        }
        connections[connection.id] = pooled
        return pooled
    }
}

/// A claim on a machine's shared connection. Release it when done, or the
/// connection stays open.
@MainActor
final class SSHLease {
    let client: SSHClient
    let purpose: SSHConnectionPool.Purpose
    fileprivate let connection: PooledSSHConnection

    /// The address the connection was made at: one of the machine's, when it
    /// has several.
    var host: String? {
        connection.connectedHost
    }
    private weak var pool: SSHConnectionPool?
    private var isReleased = false

    fileprivate init(client: SSHClient, purpose: SSHConnectionPool.Purpose, connection: PooledSSHConnection, pool: SSHConnectionPool) {
        self.client = client
        self.purpose = purpose
        self.connection = connection
        self.pool = pool
    }

    func release() {
        guard !isReleased else { return }
        isReleased = true
        if let pool {
            pool.released(self)
        } else {
            connection.release(idleTimeout: .zero)
        }
    }
}

/// One machine's SSH connection and how many leases use it.
@MainActor
private final class PooledSSHConnection {
    let machineID: UUID
    let signature: String
    private let connection: SavedSSHConnection
    private let onChange: () -> Void

    private var client: SSHClient?
    /// The address `client` connected at.
    private(set) var connectedHost: String?
    private var connectTask: Task<SSHClient, Error>?
    private var users = 0
    private var idleTask: Task<Void, Never>?
    private var isRetired = false
    private(set) var isClosed = false

    init(connection: SavedSSHConnection, signature: String, onChange: @escaping () -> Void) {
        self.machineID = connection.id
        self.connection = connection
        self.signature = signature
        self.onChange = onChange
    }

    /// Addresses and login: a change means a new connection.
    static func signature(of connection: SavedSSHConnection) -> String {
        let hosts = connection.candidateHosts.map { $0.lowercased() }.joined(separator: ",")
        return "\(hosts)|\(connection.port)|\(connection.username)"
    }

    var isConnected: Bool {
        client?.isConnected ?? false
    }

    func use(
        authentication: @escaping () -> SSHAuthenticationMethod,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) async throws -> SSHClient {
        users += 1
        idleTask?.cancel()
        idleTask = nil

        do {
            if let client, client.isConnected {
                return client
            }
            // Dropped since last used: start over.
            if let dead = client {
                client = nil
                Task { try? await dead.close() }
            }

            let task = connectTask ?? startConnecting(authentication: authentication, askToTrust: askToTrust)
            return try await task.value
        } catch {
            users -= 1
            if users == 0 { closeIfUnused() }
            throw error
        }
    }

    func release(idleTimeout: Duration) {
        users = max(0, users - 1)
        guard users == 0 else { return }
        if isRetired || idleTimeout == .zero {
            closeIfUnused()
            return
        }
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: idleTimeout)
            guard !Task.isCancelled else { return }
            self?.closeIfUnused()
        }
    }

    /// Replaced by a new connection: close once nobody's using this one.
    func retire(idleTimeout: Duration) {
        isRetired = true
        if users == 0 { closeIfUnused() }
    }

    private func startConnecting(
        authentication: @escaping () -> SSHAuthenticationMethod,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) -> Task<SSHClient, Error> {
        let connection = connection
        let method = authentication()
        let task = Task<SSHClient, Error> { [weak self] in
            // With several addresses, the first that answers.
            let hosts = connection.candidateHosts
            let host = await ReachableAddress.pick(from: hosts, port: connection.port)
            let validator = TOFUHostKeyValidator(host: host, port: connection.port, otherHosts: hosts, decide: askToTrust)
            do {
                let client = try await SSHClient.connect(
                    host: host,
                    port: connection.port,
                    authenticationMethod: method,
                    hostKeyValidator: .custom(validator),
                    reconnect: .never,
                    connectTimeout: .seconds(15)
                )
                self?.didConnect(client, at: host)
                return client
            } catch {
                // Check every address again next time.
                ReachableAddress.forget(hosts, port: connection.port)
                self?.connectTask = nil
                throw error
            }
        }
        connectTask = task
        return task
    }

    private func didConnect(_ client: SSHClient, at host: String) {
        connectTask = nil
        self.client = client
        connectedHost = host
        // Refresh Settings → Machines when the connection drops.
        let onChange = onChange
        client.onDisconnect {
            Task { @MainActor in onChange() }
        }
        onChange()
        // Everyone waiting gave up while it connected.
        if users == 0 {
            closeIfUnused()
        }
    }

    private func closeIfUnused() {
        guard users == 0 else { return }
        idleTask?.cancel()
        idleTask = nil
        guard let client else {
            if connectTask == nil, isRetired { isClosed = true }
            return
        }
        self.client = nil
        if isRetired { isClosed = true }
        onChange()
        Task { try? await client.close() }
    }
}
