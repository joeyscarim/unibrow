import SwiftUI

struct TerminalConnectionsView: View {
    @EnvironmentObject private var sshConnectionsStore: SavedSSHConnectionsStore
    @State private var connectionToEdit: SavedSSHConnection?

    var body: some View {
        NavigationStack {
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
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(connection.name)

                                    Text(connection.displayAddress)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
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
                SSHSessionView(connection: connection)
            }
            .sheet(item: $connectionToEdit) { connection in
                NavigationStack {
                    AddSSHConnectionView(connectionToEdit: connection)
                }
            }
        }
    }
}

#Preview {
    TerminalConnectionsView()
        .environmentObject(SavedSSHConnectionsStore())
}
