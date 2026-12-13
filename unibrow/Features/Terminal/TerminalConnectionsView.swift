import SwiftUI

/// The Terminal tab: machines with SSH.
struct TerminalConnectionsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @EnvironmentObject private var machineStatus: MachineStatusStore
    @Environment(\.appTheme) private var appTheme
    @StateObject private var sessionRegistry = SSHSessionRegistry()
    @State private var navigationPath: [SavedSSHConnection] = []
    @State private var editing: MachineSheet?
    @AppStorage(MachineListLayout.terminalStorageKey) private var layout = MachineListLayout.list

    /// The machine's terminal theme, or the app's if it doesn't have one.
    private func terminalTheme(forMachineID id: UUID) -> AppTheme {
        machinesStore.machine(withID: id)?.ssh?.terminalTheme.flatMap(AppTheme.init(rawValue:)) ?? appTheme
    }

    private var machines: [Machine] {
        machinesStore.machines.filter(\.appearsInTerminal)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            MachineCollection(layout: layout, machines: machines) { machine in
                if let connection = machine.sshConnection {
                    NavigationLink(value: connection) {
                        machineLabel(machine, connection: connection)
                    }
                }
            } actions: { machine in
                Button {
                    editing = .edit(machine)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            } empty: {
                ContentUnavailableView {
                    Label("No Machines", systemImage: "apple.terminal")
                } description: {
                    Text("Add a computer or server with SSH turned on.")
                } actions: {
                    Button("Add Machine") {
                        editing = .add
                    }
                }
            }
            // All machines, not just these: the checks are shared with the other tabs.
            .refreshable {
                await machineStatus.refresh(machinesStore.machines)
            }
            .task(id: machinesStore.machines) {
                await machineStatus.refresh(machinesStore.machines)
            }
            .navigationTitle("Terminal")
            .toolbar {
                if !machines.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        MachineLayoutToggle(layout: $layout)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = .add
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
                    switch sheet {
                    case .add: MachineFormView()
                    case .edit(let machine): MachineFormView(machine: machine)
                    }
                }
            }
        }
        .onChange(of: navigationPath) { _, path in
            // Popping back to the list ends the session; switching tabs does not.
            sessionRegistry.closeSessions(keeping: Set(path.map(\.id)))
        }
    }

    @ViewBuilder
    private func machineLabel(_ machine: Machine, connection: SavedSSHConnection) -> some View {
        switch layout {
        case .list:
            MachineRowLabel(icon: machine.displayIcon, name: machine.name, address: connection.displayAddress) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
                MachineServiceStatus(machine: machine, service: .ssh, title: "SSH")
            }
        case .tiles:
            MachineTileLabel(icon: machine.displayIcon, name: machine.name, address: connection.displayAddress) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
            } labels: {
                MachineServiceStatus(machine: machine, service: .ssh, title: "SSH")
            }
        }
    }
}
