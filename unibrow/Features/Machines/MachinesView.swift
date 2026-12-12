import SwiftUI

/// The Machines tab: every computer, what it offers (file sharing, SSH) and
/// whether each answers right now. Adding and editing machines happens here;
/// Files and Terminal list the same machines.
struct MachinesView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var status: MachineStatusStore
    @State private var editing: MachineSheet?
    @State private var machineToDelete: Machine?
    @AppStorage(MachineListLayout.machinesStorageKey) private var layout = MachineListLayout.list

    var body: some View {
        NavigationStack {
            MachineCollection(
                layout: layout,
                machines: machinesStore.machines,
                onMove: { source, destination in
                    machinesStore.move(fromOffsets: source, toOffset: destination)
                }
            ) { machine in
                Button {
                    editing = .edit(machine)
                } label: {
                    MachineRow(machine: machine, layout: layout)
                }
                .tint(.primary)
            } actions: { machine in
                if layout == .tiles {
                    Button {
                        editing = .edit(machine)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                }
                Button(role: .destructive) {
                    machineToDelete = machine
                } label: {
                    Label("Delete", systemImage: "trash")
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
            .toolbar {
                if !machinesStore.machines.isEmpty {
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
}

/// Which form the Machines tab (or Files and Terminal) has open.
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
    let layout: MachineListLayout
    @EnvironmentObject private var sshPool: SSHConnectionPool

    var body: some View {
        switch layout {
        case .list:
            MachineRowLabel(
                icon: machine.displayIcon,
                name: machine.name,
                address: machine.host,
                detail: openIn
            ) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
                services(smbTitle: shareSummary)
            }
        case .tiles:
            MachineTileLabel(
                icon: machine.displayIcon,
                name: machine.name,
                address: machine.host,
                detail: openIn
            ) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
            } labels: {
                // A tile is too narrow for the share count.
                services(smbTitle: "SMB")
            }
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

