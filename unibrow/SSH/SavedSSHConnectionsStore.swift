import Foundation
import Combine

@MainActor
final class SavedSSHConnectionsStore: ObservableObject {
    @Published private(set) var connections: [SavedSSHConnection] = [] {
        didSet {
            save()
        }
    }

    private let storageKey = "saved_ssh_connections"

    init() {
        load()
    }

    func add(_ connection: SavedSSHConnection, password: String) {
        KeychainService.savePassword(password, account: connection.keychainAccount)
        connections.append(connection)
    }

    func update(_ connection: SavedSSHConnection, password: String) {
        guard let index = connections.firstIndex(where: { $0.id == connection.id }) else { return }
        KeychainService.savePassword(password, account: connection.keychainAccount)
        connections[index] = connection
    }

    /// Adds connections from a backup, skipping any already here. Backups carry
    /// no passwords, so a password already in this device's Keychain is kept.
    /// Returns how many were added.
    @discardableResult
    func restore(_ restored: [SavedSSHConnection]) -> Int {
        let existing = Set(connections.map(\.id))
        let new = restored.filter { !existing.contains($0.id) }
        if !new.isEmpty { connections.append(contentsOf: new) }
        return new.count
    }

    func delete(_ connection: SavedSSHConnection) {
        KeychainService.deletePassword(account: connection.keychainAccount)
        connections.removeAll { $0.id == connection.id }
    }

    func password(for connection: SavedSSHConnection) -> String {
        KeychainService.loadPassword(account: connection.keychainAccount)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(connections) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private func load() {
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode([SavedSSHConnection].self, from: data)
        else {
            connections = []
            return
        }

        connections = decoded
    }
}
