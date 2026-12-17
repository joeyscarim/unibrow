import Foundation
import Combine

/// Keeps SSH sessions alive while their screen is in the Terminal tab's navigation stack
/// (so switching tabs doesn't drop the connection) and closes them once popped.
@MainActor
final class SSHSessionRegistry: ObservableObject {
    private var sessions: [UUID: SSHSession] = [:]

    /// The open session for this connection, or a new one. `password` is only
    /// read when a new session is made.
    func session(for connection: SavedSSHConnection, pool: SSHConnectionPool, password: () -> String) -> SSHSession {
        if let existing = sessions[connection.id] {
            return existing
        }

        let session = SSHSession(connection: connection, password: password(), pool: pool)
        sessions[connection.id] = session
        return session
    }

    /// Carries on in a quick action's shell in this connection's session, unless
    /// that session already has a shell open; then the quick action's is closed.
    func adopt(_ handoff: QuickActionHandoff, for connection: SavedSSHConnection, pool: SSHConnectionPool, password: () -> String) {
        let session = session(for: connection, pool: pool, password: password)
        if !session.adopt(handoff) {
            handoff.discard()
        }
    }

    func closeSessions(keeping activeIDs: Set<UUID>) {
        for (id, session) in sessions where !activeIDs.contains(id) {
            session.disconnect()
            sessions[id] = nil
        }
    }
}
