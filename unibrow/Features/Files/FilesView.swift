import SwiftUI

/// The Files tab: machines with file sharing. A machine with one share opens
/// straight into it; with several, it lists them first.
struct FilesView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var smbStore: SMBStore
    @State private var navigationPath = NavigationPath()
    @State private var editing: MachineSheet?
    @State private var addingMachine = false

    private var machines: [Machine] {
        machinesStore.machines.filter(\.appearsInFiles)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                if machines.isEmpty {
                    ContentUnavailableView {
                        Label("No Machines", systemImage: "externaldrive.badge.questionmark")
                    } description: {
                        Text("Tap + to add a computer or NAS with file sharing (SMB).")
                    }
                } else {
                    Section {
                        ForEach(machines) { machine in
                            machineLink(machine)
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
            .listStyle(.insetGrouped)
            .navigationTitle("Files")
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
            .navigationDestination(for: FilesMachineRoute.self) { route in
                if let machine = machinesStore.machine(withID: route.machineID) {
                    FilesPlacesView(machine: machine)
                } else {
                    missingMachine
                }
            }
            .navigationDestination(for: FilesPlace.self) { place in
                if let machine = machinesStore.machine(withID: place.machineID),
                   let share = machine.smb?.shares.first(where: { $0.id == place.shareID }) {
                    ConnectionFilesView(machine: machine, share: share)
                        .environment(\.filesNavigateToDepth) { depth in
                            // The stack is [places?, share, folder, folder, ...],
                            // so a folder at `depth` sits at position
                            // stackOffset + depth + 1.
                            let extra = navigationPath.count - (place.stackOffset + depth + 1)
                            if extra > 0 {
                                navigationPath.removeLast(extra)
                            }
                        }
                } else {
                    missingMachine
                }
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
                    MachineFormView(preset: .smb)
                }
            }
        }
        .onChange(of: navigationPath.count) { _, count in
            if count == 0 {
                Task {
                    await smbStore.disconnect()
                }
            }
        }
    }

    /// One share opens straight in; several show the list of places first.
    @ViewBuilder
    private func machineLink(_ machine: Machine) -> some View {
        if let shares = machine.smb?.shares, shares.count == 1, let share = shares.first {
            NavigationLink(value: FilesPlace(machineID: machine.id, shareID: share.id, stackOffset: 0)) {
                FilesMachineRow(machine: machine)
            }
        } else {
            NavigationLink(value: FilesMachineRoute(machineID: machine.id)) {
                FilesMachineRow(machine: machine)
            }
        }
    }

    private var missingMachine: some View {
        ContentUnavailableView("Machine Not Found", systemImage: "questionmark.folder")
    }
}

/// A machine's list of places (its shares) in Files.
struct FilesMachineRoute: Hashable {
    let machineID: UUID
}

/// One share of a machine, opened in Files.
struct FilesPlace: Hashable {
    let machineID: UUID
    let shareID: UUID
    /// How many screens sit before this one in the Files stack (1 when it was
    /// opened from the machine's list of places).
    let stackOffset: Int
}

private struct FilesMachineRow: View {
    let machine: Machine

    var body: some View {
        HStack(spacing: 12) {
            ConnectionIconView(icon: machine.displayIcon, size: 34)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(machine.name)
                    ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
                }

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var subtitle: String {
        let shares = machine.smb?.shares ?? []
        if shares.count == 1, let share = shares.first {
            return "\(machine.host)/\(share.name)"
        }
        return "\(machine.host) · \(shares.count) shares"
    }
}

/// The places on one machine: each SMB share.
private struct FilesPlacesView: View {
    let machine: Machine

    var body: some View {
        List {
            Section("Shares") {
                ForEach(machine.smb?.shares ?? []) { share in
                    NavigationLink(value: FilesPlace(machineID: machine.id, shareID: share.id, stackOffset: 1)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(share.displayName)
                                if share.label != nil {
                                    Text(share.name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: "externaldrive.connected.to.line.below")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(machine.name)
    }
}
