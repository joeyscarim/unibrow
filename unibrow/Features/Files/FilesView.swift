import SwiftUI

/// The Files tab: machines with file sharing or SSH. A machine with one place
/// (a share, or its SSH home folder over SFTP) opens straight into it; with
/// several, it lists them first.
struct FilesView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machineStatus: MachineStatusStore
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore
    @State private var navigationPath = NavigationPath()
    @State private var editing: MachineSheet?
    @AppStorage(MachineListLayout.filesStorageKey) private var layout = MachineListLayout.list
    /// Which machines' favorites are expanded (`ExpandedGroups`).
    @AppStorage("files_expanded_favorites") private var expandedFavoriteGroups = ""

    private var machines: [Machine] {
        machinesStore.machines.filter(\.appearsInFiles)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            MachineCollection(layout: layout, machines: machines, machinesTitle: "Machines") { machine in
                machineLink(machine)
            } actions: { machine in
                Button {
                    editing = .edit(machine)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            } empty: {
                ContentUnavailableView {
                    Label("No Machines", systemImage: "externaldrive.badge.questionmark")
                } description: {
                    Text("Add a computer or NAS with file sharing (SMB) or SSH turned on.")
                } actions: {
                    Button("Add Machine") {
                        editing = .add
                    }
                }
            } below: {
                favoritesSection
            }
            // All machines, not just these: the checks are shared with the other tabs.
            .refreshable {
                await machineStatus.refresh(machinesStore.machines)
            }
            .task(id: machinesStore.machines) {
                await machineStatus.refresh(machinesStore.machines)
            }
            .navigationTitle("Files")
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
                    ConnectionFilesView(machine: machine, place: place, openPath: route.openPath)
                        .environment(\.filesOpenFolders) { folders in
                            for folder in folders {
                                navigationPath.append(folder)
                            }
                        }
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
                    switch sheet {
                    case .add: MachineFormView()
                    case .edit(let machine): MachineFormView(machine: machine)
                    }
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
                FilesMachineRow(machine: machine, layout: layout)
            }
        } else {
            NavigationLink(value: FilesMachineRoute(machineID: machine.id)) {
                FilesMachineRow(machine: machine, layout: layout)
            }
        }
    }

    // MARK: - Favorites

    /// Favorites grouped by machine, in the machines' order. Only ones whose
    /// machine and place are still here.
    private var favoriteGroups: [(machine: Machine, favorites: [FavoriteFolder])] {
        machines.compactMap { machine in
            let favorites = favoritesStore.favorites.filter {
                $0.machineID == machine.id && machine.place(withID: $0.placeID) != nil
            }
            return favorites.isEmpty ? nil : (machine, favorites)
        }
    }

    /// Starred folders, below the machines: a row per machine that expands to
    /// show its favorites, like Quick Actions in Terminal.
    @ViewBuilder
    private var favoritesSection: some View {
        let groups = favoriteGroups
        if !groups.isEmpty {
            switch layout {
            case .list:
                Section("Favorites") {
                    ForEach(groups, id: \.machine.id) { group in
                        let expanded = isExpanded(group.machine)
                        MachineGroupDisclosureRow(
                            machine: group.machine,
                            title: group.machine.name,
                            count: group.favorites.count,
                            isExpanded: expanded
                        )
                        if expanded.wrappedValue {
                            ForEach(group.favorites) { favorite in
                                favoriteLink(favorite, machine: group.machine, nested: true)
                                    .swipeActions(edge: .trailing) {
                                        // Just the icon: the name didn't fit beside the row.
                                        Button(role: .destructive) {
                                            favoritesStore.remove(favorite)
                                        } label: {
                                            Image(systemName: "star.slash")
                                        }
                                        .accessibilityLabel("Remove from Favorites")
                                    }
                            }
                        }
                    }
                }
            case .tiles:
                TileSectionHeader(title: "Favorites")
                    .padding(.top, 8)
                VStack(spacing: 12) {
                    ForEach(groups, id: \.machine.id) { group in
                        let expanded = isExpanded(group.machine)
                        MachineGroupTileHeader(
                            machine: group.machine,
                            title: group.machine.name,
                            count: group.favorites.count,
                            isExpanded: expanded
                        )

                        if expanded.wrappedValue {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                                ForEach(group.favorites) { favorite in
                                    favoriteLink(favorite, machine: group.machine)
                                        .buttonStyle(.plain)
                                        .contextMenu { removeFavoriteButton(favorite) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func isExpanded(_ machine: Machine) -> Binding<Bool> {
        ExpandedGroups.binding($expandedFavoriteGroups, id: machine.id.uuidString)
    }

    /// Opens the favorite's place, then the folders down to it.
    private func favoriteLink(_ favorite: FavoriteFolder, machine: Machine, nested: Bool = false) -> some View {
        NavigationLink(value: FilesPlace(machineID: machine.id, placeID: favorite.placeID, stackOffset: 0, openPath: favorite.path)) {
            FavoriteFolderLabel(favorite: favorite, isTile: layout == .tiles)
                .padding(.leading, nested ? 40 : 0)
        }
    }

    private func removeFavoriteButton(_ favorite: FavoriteFolder) -> some View {
        Button(role: .destructive) {
            favoritesStore.remove(favorite)
        } label: {
            Label("Remove from Favorites", systemImage: "star.slash")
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
    /// A folder to open once connected, for a favorite.
    var openPath: String? = nil
}

/// A favorite folder on the Files tab, under its machine.
private struct FavoriteFolderLabel: View {
    let favorite: FavoriteFolder
    let isTile: Bool

    var body: some View {
        if isTile {
            VStack(alignment: .leading, spacing: 8) {
                icon
                Text(favorite.name)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 12) {
                icon
                Text(favorite.name)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var icon: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: 16))
            .foregroundStyle(.tint)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

private struct FilesMachineRow: View {
    let machine: Machine
    let layout: MachineListLayout

    var body: some View {
        switch layout {
        case .list:
            MachineRowLabel(icon: machine.displayIcon, name: machine.name, address: subtitle) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
                services
            }
        case .tiles:
            MachineTileLabel(icon: machine.displayIcon, name: machine.name, address: subtitle) {
                ConnectionLocationBadge(host: machine.host, setting: machine.locationSetting)
            } labels: {
                services
            }
        }
    }

    /// How Files reaches this machine, SSH's first like Settings → Machines.
    @ViewBuilder
    private var services: some View {
        if hasSFTP {
            MachineServiceStatus(machine: machine, service: .ssh, title: "SFTP")
                .padding(.trailing, 4)
        }
        if hasShares {
            MachineServiceStatus(machine: machine, service: .smb, title: "SMB")
        }
    }

    private var hasSFTP: Bool {
        machine.places.contains { if case .sftp = $0 { true } else { false } }
    }

    private var hasShares: Bool {
        machine.places.contains { if case .share = $0 { true } else { false } }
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
