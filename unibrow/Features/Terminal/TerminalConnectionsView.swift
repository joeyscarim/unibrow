import SwiftUI

/// The Terminal tab: machines with SSH.
struct TerminalConnectionsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @Environment(\.appTheme) private var appTheme
    @StateObject private var sessionRegistry = SSHSessionRegistry()
    @State private var navigationPath: [SavedSSHConnection] = []
    @State private var editing: MachineSheet?
    @State private var addingMachine = false

    /// The machine's terminal theme, or the app's if it doesn't have one.
    private func terminalTheme(forMachineID id: UUID) -> AppTheme {
        machinesStore.machine(withID: id)?.ssh?.terminalTheme.flatMap(AppTheme.init(rawValue:)) ?? appTheme
    }

    private var machines: [Machine] {
        machinesStore.machines.filter(\.appearsInTerminal)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                if machines.isEmpty {
                    ContentUnavailableView {
                        Label("No Machines", systemImage: "apple.terminal")
                    } description: {
                        Text("Tap + to add a computer or server with SSH.")
                    }
                } else {
                    Section {
                        ForEach(machines) { machine in
                            if let connection = machine.sshConnection {
                                NavigationLink(value: connection) {
                                    HStack(spacing: 12) {
                                        ConnectionIconView(icon: machine.displayIcon, size: 34)

                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                Text(machine.name)
                                                ConnectionLocationBadge(
                                                    host: machine.host,
                                                    setting: machine.locationSetting
                                                )
                                            }

                                            Text(connection.displayAddress)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button {
                                        editing = .edit(machine)
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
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
                    Button {
                        addingMachine = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Machine")
                }
            }
            .navigationDestination(for: SavedSSHConnection.self) { connection in
                let theme = terminalTheme(forMachineID: connection.id)
                SSHSessionView(session: sessionRegistry.session(for: connection, pool: sshPool) {
                    machinesStore.password(forMachineID: connection.id, kind: .ssh)
                })
                // The machine's own terminal theme, if it has one.
                .environment(\.appTheme, theme)
                .tint(theme.accent)
            }
            .sheet(item: $editing) { sheet in
                NavigationStack {
                    if case .edit(let machine) = sheet {
                        MachineFormView(machine: machine)
                    }
                }
            }
            .sheet(isPresented: $addingMachine) {
                NavigationStack {
                    MachineFormView(preset: .ssh)
                }
            }
        }
        .onChange(of: navigationPath) { _, path in
            // Popping back to the list ends the session; switching tabs does not.
            sessionRegistry.closeSessions(keeping: Set(path.map(\.id)))
        }
    }
}
