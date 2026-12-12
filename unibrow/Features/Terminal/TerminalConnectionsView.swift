import SwiftUI

/// The Terminal tab: machines with SSH.
struct TerminalConnectionsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @Environment(\.appTheme) private var appTheme
    @StateObject private var sessionRegistry = SSHSessionRegistry()
    @State private var navigationPath: [SavedSSHConnection] = []
    @State private var editing: MachineSheet?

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
                        Text("Add a computer or server in the Machines tab, with SSH turned on.")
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

                                            TaggedAddressLine(tags: ["SSH"], address: connection.displayAddress)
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
        }
        .onChange(of: navigationPath) { _, path in
            // Popping back to the list ends the session; switching tabs does not.
            sessionRegistry.closeSessions(keeping: Set(path.map(\.id)))
        }
    }
}
