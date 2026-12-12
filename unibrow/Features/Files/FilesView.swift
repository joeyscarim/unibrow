import SwiftUI

/// The Files tab: machines with file sharing or SSH. A machine with one place
/// (a share, or its SSH home folder over SFTP) opens straight into it; with
/// several, it lists them first.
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
                        Text("Tap + to add a computer or NAS with file sharing (SMB) or SSH.")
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
            .navigationDestination(for: FilesPlace.self) { route in
                if let machine = machinesStore.machine(withID: route.machineID),
                   let place = machine.place(withID: route.placeID) {
                    ConnectionFilesView(machine: machine, place: place)
                        .environment(\.filesNavigateToDepth) { depth in
                            // The stack is [places?, place, folder, folder, ...],
                            // so a folder at `depth` sits at position
                            // stackOffset + depth + 1.
                            let extra = navigationPath.count - (route.stackOffset + depth + 1)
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

    /// One place opens straight in; several show the list of places first.
    @ViewBuilder
    private func machineLink(_ machine: Machine) -> some View {
        let places = machine.places
        if places.count == 1, let place = places.first {
            NavigationLink(value: FilesPlace(machineID: machine.id, placeID: machine.placeID(of: place), stackOffset: 0)) {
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

/// One place on a machine (a share, or SFTP), opened in Files.
struct FilesPlace: Hashable {
    let machineID: UUID
    /// `Machine.placeID(of:)`.
    let placeID: String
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

                HStack(spacing: 6) {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 4) {
                        ForEach(protocols, id: \.self) { name in
                            Text(name)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    // The tags always show in full; a long address shortens instead.
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Connects over \(protocols.joined(separator: " and "))")
                }
            }
        }
    }

    /// How Files reaches this machine, SSH's first like the Machines tab.
    private var protocols: [String] {
        let places = machine.places
        var names: [String] = []
        if places.contains(where: { if case .sftp = $0 { true } else { false } }) { names.append("SFTP") }
        if places.contains(where: { if case .share = $0 { true } else { false } }) { names.append("SMB") }
        return names
    }

    private var subtitle: String {
        let places = machine.places
        if places.count == 1, let place = places.first {
            switch place {
            case .share(let share): return "\(machine.host)/\(share.name)"
            case .sftp: return machine.displayAddress
            }
        }
        return "\(machine.host) · \(places.count) places"
    }
}

/// The places on one machine: each SMB share, then SFTP.
private struct FilesPlacesView: View {
    let machine: Machine

    var body: some View {
        List {
            let places = machine.places
            let shares = places.filter { if case .share = $0 { true } else { false } }
            let sftp = places.filter { if case .sftp = $0 { true } else { false } }

            if !shares.isEmpty {
                Section("Shares") {
                    ForEach(shares, id: \.self) { placeRow($0) }
                }
            }
            if !sftp.isEmpty {
                Section {
                    ForEach(sftp, id: \.self) { placeRow($0) }
                } header: {
                    Text("SSH")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(machine.name)
    }

    private func placeRow(_ place: MachinePlace) -> some View {
        NavigationLink(value: FilesPlace(machineID: machine.id, placeID: machine.placeID(of: place), stackOffset: 1)) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.title)
                    if let subtitle = place.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: place.systemImage)
            }
        }
    }
}
