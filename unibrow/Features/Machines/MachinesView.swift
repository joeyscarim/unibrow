import SwiftUI

/// The Machines tab: every computer, what it offers (file sharing, SSH) and
/// whether each answers right now. Adding and editing machines happens here;
/// Files and Terminal list the same machines.
struct MachinesView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @StateObject private var status = MachineStatusStore()
    @State private var editing: MachineSheet?
    @State private var machineToDelete: Machine?

    var body: some View {
        NavigationStack {
            List {
                if machinesStore.machines.isEmpty {
                    ContentUnavailableView {
                        Label("No Machines", systemImage: "server.rack")
                    } description: {
                        Text("Add a computer, NAS or server, then turn on file sharing, SSH or both.")
                    } actions: {
                        Button("Add Machine") {
                            editing = .add
                        }
                    }
                } else {
                    Section {
                        ForEach(machinesStore.machines) { machine in
                            Button {
                                editing = .edit(machine)
                            } label: {
                                MachineRow(machine: machine, status: status)
                            }
                            .tint(.primary)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    machineToDelete = machine
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                        .onMove { source, destination in
                            machinesStore.move(fromOffsets: source, toOffset: destination)
                        }
                    } footer: {
                        Text("Green means the service answered just now. Pull down to check again.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Machines")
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
    @ObservedObject var status: MachineStatusStore
    @EnvironmentObject private var sshPool: SSHConnectionPool

    var body: some View {
        HStack(spacing: 12) {
            ConnectionIconView(icon: machine.displayIcon, size: 38)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(machine.name)
                    ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
                }

                Text(machine.host)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    if machine.smb != nil {
                        ServiceStatusLabel(
                            title: shareSummary,
                            reachability: status.status(of: machine, .smb)
                        )
                    }
                    if machine.ssh != nil {
                        ServiceStatusLabel(
                            title: "SSH",
                            // A connection open right now beats a check from earlier.
                            reachability: sshPool.isConnected(machine.id) ? .online : status.status(of: machine, .ssh)
                        )
                    }
                }
                .padding(.top, 2)

                if let openIn {
                    Label(openIn, systemImage: "link")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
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

private struct ServiceStatusLabel: View {
    let title: String
    let reachability: MachineStatusStore.Reachability?

    var body: some View {
        HStack(spacing: 5) {
            Group {
                if reachability == .checking {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                }
            }
            .frame(width: 10, height: 10)

            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(accessibilityStatus)")
    }

    private var color: Color {
        switch reachability {
        case .online: .green
        case .offline: .red
        case .checking, nil: .gray
        }
    }

    private var accessibilityStatus: String {
        switch reachability {
        case .online: "online"
        case .offline: "not responding"
        case .checking: "checking"
        case nil: "unknown"
        }
    }
}
