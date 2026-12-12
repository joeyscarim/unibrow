import SwiftUI

struct TerminalConnectionsView: View {
    @EnvironmentObject private var sshConnectionsStore: SavedSSHConnectionsStore
    @StateObject private var sessionRegistry = SSHSessionRegistry()
    @State private var navigationPath: [SavedSSHConnection] = []
    @State private var connectionToEdit: SavedSSHConnection?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                Section("Saved Connections") {
                    if sshConnectionsStore.connections.isEmpty {
                        ContentUnavailableView(
                            "No Connections",
                            systemImage: "apple.terminal",
                            description: Text("Tap + to add an SSH connection.")
                        )
                    } else {
                        ForEach(sshConnectionsStore.connections) { connection in
                            NavigationLink(value: connection) {
                                HStack(spacing: 12) {
                                    ConnectionIconView(icon: connection.displayIcon, size: 34)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(connection.name)
                                            ConnectionLocationBadge(
                                                host: connection.host,
                                                setting: connection.location ?? .automatic
                                            )
                                        }

                                        Text(connection.displayAddress)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    sshConnectionsStore.delete(connection)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }

                                Button {
                                    connectionToEdit = connection
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Terminal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        AddSSHConnectionView()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .navigationDestination(for: SavedSSHConnection.self) { connection in
                SSHSessionView(session: sessionRegistry.session(for: connection))
            }
            .sheet(item: $connectionToEdit) { connection in
                NavigationStack {
                    AddSSHConnectionView(connectionToEdit: connection)
                }
            }
        }
        .onChange(of: navigationPath) { _, path in
            // Popping back to the list ends the session; switching tabs does not.
            sessionRegistry.closeSessions(keeping: Set(path.map(\.id)))
        }
    }
}

#Preview {
    TerminalConnectionsView()
        .environmentObject(SavedSSHConnectionsStore())
}
