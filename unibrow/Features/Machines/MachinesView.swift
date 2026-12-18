import SwiftUI

/// Settings → Machines: every computer, what it offers (file sharing, SSH)
/// and whether each answers right now. Machines are added, edited, deleted and
/// reordered here; Files and Terminal list the same machines, and can add and
/// edit them too.
struct MachinesView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var status: MachineStatusStore
    @State private var editing: MachineSheet?
    @State private var machineToDelete: Machine?
    /// The machine whose Get Info sheet is open.
    @State private var infoMachine: Machine?

    var body: some View {
        MachineCollection(
            // Always a list: this is for setting machines up, not using them.
            layout: .list,
            machines: machinesStore.machines,
            onMove: { source, destination in
                machinesStore.move(fromOffsets: source, toOffset: destination)
            },
            machinesFooter: "The computers, servers and NAS you connect to. Files and Terminal list these same machines."
        ) { machine in
            Button {
                editing = .edit(machine)
            } label: {
                MachineRow(machine: machine)
            }
            .tint(.primary)
        } actions: { machine in
            Button(role: .destructive) {
                machineToDelete = machine
            } label: {
                Label("Delete", systemImage: "trash")
            }
            if machine.ssh != nil {
                Button {
                    infoMachine = machine
                } label: {
                    Label("Get Info", systemImage: "info.circle")
                }
                .tint(.blue)
            }
        } empty: {
            ContentUnavailableView {
                Label("No Machines", systemImage: "externaldrive")
            } description: {
                Text("Add a computer, NAS or server, then turn on file sharing, SSH or both.")
            } actions: {
                Button("Add Machine") {
                    editing = .add
                }
            }
        }
        .navigationTitle("Machines")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editing = .add
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Machine")
            }
        }
        .refreshable {
            await status.refresh(machinesStore.machines)
        }
        .task(id: machinesStore.machines) {
            await status.refresh(machinesStore.machines)
        }
        .sheet(item: $editing) { sheet in
            NavigationStack {
                switch sheet {
                case .add: MachineFormView()
                case .edit(let machine): MachineFormView(machine: machine)
                }
            }
        }
        .machineInfoSheet(for: $infoMachine)
        .confirmationDialog(
            "Delete “\(machineToDelete?.name ?? "")”?",
            isPresented: Binding(
                get: { machineToDelete != nil },
                set: { if !$0 { machineToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: machineToDelete
        ) { machine in
            Button("Delete Machine", role: .destructive) {
                machinesStore.delete(machine)
            }
        } message: { _ in
            Text("Its saved passwords are removed too.")
        }
    }
}

/// Which machine form Settings → Machines, Files or Terminal has open.
enum MachineSheet: Identifiable {
    case add
    case edit(Machine)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let machine): machine.id.uuidString
        }
    }
}

private struct MachineRow: View {
    let machine: Machine
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @EnvironmentObject private var status: MachineStatusStore

    var body: some View {
        // With several addresses, the one it answers at, and how many more.
        let host = status.address(of: machine)
        let others = ReachableAddress.clean(machine.addresses).count - 1
        MachineRowLabel(
            icon: machine.displayIcon,
            name: machine.name,
            address: others > 0 ? "\(host) + \(others) more" : host,
            detail: openIn
        ) {
            ConnectionLocationBadge(host: host, setting: machine.locationSetting)
            services(smbTitle: shareSummary)
        }
    }

    @ViewBuilder
    private func services(smbTitle: String) -> some View {
        if machine.ssh != nil {
            MachineServiceStatus(machine: machine, service: .ssh, title: "SSH")
                .padding(.trailing, 4)
        }
        if machine.smb != nil {
            MachineServiceStatus(machine: machine, service: .smb, title: smbTitle)
        }
    }

    /// e.g. "Open in Terminal and Files": what's using the SSH connection.
    private var openIn: String? {
        let using = SSHConnectionPool.Purpose.allCases.filter { (sshPool.activity[machine.id]?[$0] ?? 0) > 0 }
        guard !using.isEmpty else { return nil }
        let names = using.map(\.rawValue)
        let list = names.count > 1
            ? names.dropLast().joined(separator: ", ") + " and " + names.last!
            : names[0]
        return "Open in \(list)"
    }

    private var shareSummary: String {
        let count = machine.smb?.shares.count ?? 0
        return count == 1 ? "SMB" : "SMB · \(count) shares"
    }
}

