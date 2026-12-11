import Foundation
import Combine

/// Keeps SSH sessions alive while their screen is in the Terminal tab's navigation stack
/// (so switching tabs doesn't drop the connection) and closes them once popped.
@MainActor
final class SSHSessionRegistry: ObservableObject {
    private var sessions: [UUID: SSHSession] = [:]

    func session(for connection: SavedSSHConnection) -> SSHSession {
        if let existing = sessions[connection.id] {
            return existing
        }

        let session = SSHSession(
            connection: connection,
            password: KeychainService.loadPassword(account: connection.keychainAccount)
        )
        sessions[connection.id] = session
        return session
    }

    func closeSessions(keeping activeIDs: Set<UUID>) {
        for (id, session) in sessions where !activeIDs.contains(id) {
            session.disconnect()
            sessions[id] = nil
        }
    }
}
