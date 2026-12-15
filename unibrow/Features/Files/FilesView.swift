import SwiftUI
import UniformTypeIdentifiers

/// The Files tab: machines with file sharing or SSH. A machine with one place
/// (a share, or its SSH home folder over SFTP) opens straight into it; with
/// several, it lists them first. Folders picked from the Files app are listed
/// under "Files App", a row each.
struct FilesView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machineStatus: MachineStatusStore
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore
    @EnvironmentObject private var filesAppFolders: FilesAppFoldersStore
    @State private var navigationPath = NavigationPath()
    @State private var editing: MachineSheet?
    /// The machine whose Get Info sheet is open.
    @State private var infoMachine: Machine?
    @State private var showingFolderPicker = false
    @State private var folderPickerError: String?
    @State private var renamingFolder: FilesAppFolder?
    @State private var newFolderName = ""
    @AppStorage(MachineListLayout.filesStorageKey) private var layout = MachineListLayout.list
    /// Which machines' favorites are expanded (`ExpandedGroups`).
    @AppStorage("files_expanded_favorites") private var expandedFavoriteGroups = ""

    private var machines: [Machine] {
        machinesStore.machines.filter(\.appearsInFiles)
    }

    /// With no machines the tab is a plain list, whatever the layout setting.
    private var effectiveLayout: MachineListLayout {
        machines.isEmpty ? .list : layout
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            MachineCollection(layout: layout, machines: machines, machinesTitle: "Machines", showsBelowWhenEmpty: true) { machine in
                machineLink(machine)
            } actions: { machine in
                Button {
                    editing = .edit(machine)
                } label: {
                    Label("Edit", systemImage: "pencil")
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
                if filesAppFolders.folders.isEmpty {
                    ContentUnavailableView {
                        Label("No Machines", systemImage: "externaldrive.badge.questionmark")
                    } description: {
                        Text("Add a computer or NAS with file sharing (SMB) or SSH turned on, or a folder from the Files app.")
                    } actions: {
                        Button("Add Machine") {
                            editing = .add
                        }
                        Button("Add Folder from Files") {
                            showingFolderPicker = true
                        }
                    }
                }
            } below: {
                filesAppSection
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
                    Menu {
                        Button {
                            editing = .add
                        } label: {
                            Label("Add Machine", systemImage: "desktopcomputer")
                        }
                        Button {
                            showingFolderPicker = true
                        } label: {
                            Label("Add Folder from Files", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add")
                }
            }
            .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
                addFolder(result)
            }
            .alert("Couldn't Add Folder", isPresented: Binding(
                get: { folderPickerError != nil },
                set: { if !$0 { folderPickerError = nil } }
            )) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(folderPickerError ?? "")
            }
            .alert("Rename Folder", isPresented: Binding(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } }
            )) {
                TextField("Name", text: $newFolderName)
                Button("Rename") {
                    if let folder = renamingFolder {
                        filesAppFolders.rename(folder, to: newFolderName)
                    }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Only changes the name here, not in the Files app.")
            }
            .navigationDestination(for: FilesMachineRoute.self) { route in
                if let machine = machinesStore.machine(withID: route.machineID) {
                    FilesPlacesView(machine: machine)
                } else {
                    missingMachine
                }
            }
            .navigationDestination(for: FilesPlace.self) { route in
                if route.machineID == FilesAppFolder.machineID {
                    if let folder = filesAppFolders.folder(withPlaceID: route.placeID) {
                        placeScreen(.filesApp(folder), route: route)
                    } else {
                        ContentUnavailableView("Folder Not Found", systemImage: "questionmark.folder")
                    }
                } else if let machine = machinesStore.machine(withID: route.machineID),
                          let place = machine.place(withID: route.placeID) {
                    placeScreen(.machine(machine, place), route: route)
                } else {
                    missingMachine
                }
            }
            .machineInfoSheet(for: $infoMachine)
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

    private func placeScreen(_ source: ConnectionFilesView.Source, route: FilesPlace) -> some View {
        ConnectionFilesView(source: source, openPath: route.openPath)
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
    }

    /// Keeps the picked folder and opens it.
    private func addFolder(_ result: Result<URL, Error>) {
        do {
            let folder = try filesAppFolders.add(try result.get())
            navigationPath.append(FilesPlace(machineID: FilesAppFolder.machineID, placeID: folder.placeID, stackOffset: 0))
        } catch {
            folderPickerError = error.localizedDescription
        }
    }

    // MARK: - Files App

    /// The folders picked from the Files app, a row (or tile) each that opens
    /// the folder, like favorites.
    @ViewBuilder
    private var filesAppSection: some View {
        let folders = filesAppFolders.folders
        if !folders.isEmpty {
            switch effectiveLayout {
            case .list:
                Section(FilesAppGroup.title) {
                    ForEach(folders) { folder in
                        filesAppFolderLink(folder)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                // Just the icons, like removing a favorite.
                                Button(role: .destructive) {
                                    filesAppFolders.remove(folder)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .accessibilityLabel("Remove")
                                Button {
                                    startRenaming(folder)
                                } label: {
                                    Image(systemName: "pencil")
                                }
                                .accessibilityLabel("Rename")
                            }
                            .contextMenu { filesAppFolderActions(folder) }
                    }
                }
            case .tiles:
                TileSectionHeader(title: FilesAppGroup.title)
                    .padding(.top, 8)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(folders) { folder in
                        filesAppFolderLink(folder)
                            .buttonStyle(.plain)
                            .contextMenu { filesAppFolderActions(folder) }
                    }
                }
            }
        }
    }

    private func filesAppFolderLink(_ folder: FilesAppFolder) -> some View {
        NavigationLink(value: FilesPlace(machineID: FilesAppFolder.machineID, placeID: folder.placeID, stackOffset: 0)) {
            FolderLinkLabel(name: folder.name, isTile: effectiveLayout == .tiles) {
                ConnectionIconView(icon: .symbol(name: folder.systemImage, color: .gray), size: 28)
            }
        }
    }

    @ViewBuilder
    private func filesAppFolderActions(_ folder: FilesAppFolder) -> some View {
        Button {
            startRenaming(folder)
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button(role: .destructive) {
            filesAppFolders.remove(folder)
        } label: {
            Label("Remove", systemImage: "minus.circle")
        }
    }

    private func startRenaming(_ folder: FilesAppFolder) {
        newFolderName = folder.name
        renamingFolder = folder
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

    /// Favorites grouped by machine, in the machines' order, then those in
    /// Files App folders. Only ones whose machine (or folder) and place are
    /// still here.
    private var favoriteGroups: [FavoriteGroup] {
        var groups = machines.compactMap { machine -> FavoriteGroup? in
            let favorites = favoritesStore.favorites.filter {
                $0.machineID == machine.id && machine.place(withID: $0.placeID) != nil
            }
            return favorites.isEmpty ? nil : FavoriteGroup(machineID: machine.id, machine: machine, title: machine.name, favorites: favorites)
        }
        let filesApp = favoritesStore.favorites.filter {
            $0.machineID == FilesAppFolder.machineID && filesAppFolders.folder(withPlaceID: $0.placeID) != nil
        }
        if !filesApp.isEmpty {
            groups.append(FavoriteGroup(machineID: FilesAppFolder.machineID, icon: FilesAppGroup.icon, title: FilesAppGroup.title, favorites: filesApp))
        }
        return groups
    }

    private struct FavoriteGroup {
        let machineID: UUID
        var machine: Machine? = nil
        var icon: ConnectionIcon? = nil
        let title: String
        let favorites: [FavoriteFolder]
    }

    /// Starred folders, below the machines: a row per machine that expands to
    /// show its favorites, like Quick Actions in Terminal.
    @ViewBuilder
    private var favoritesSection: some View {
        let groups = favoriteGroups
        if !groups.isEmpty {
            switch effectiveLayout {
            case .list:
                Section("Favorites") {
                    ForEach(groups, id: \.machineID) { group in
                        let expanded = isExpanded(group.machineID)
                        MachineGroupDisclosureRow(
                            machine: group.machine,
                            icon: group.icon,
                            title: group.title,
                            count: group.favorites.count,
                            isExpanded: expanded
                        )
                        if expanded.wrappedValue {
                            ForEach(group.favorites) { favorite in
                                favoriteLink(favorite, machineID: group.machineID, nested: true)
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
                    ForEach(groups, id: \.machineID) { group in
                        let expanded = isExpanded(group.machineID)
                        MachineGroupTileHeader(
                            machine: group.machine,
                            icon: group.icon,
                            title: group.title,
                            count: group.favorites.count,
                            isExpanded: expanded
                        )

                        if expanded.wrappedValue {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                                ForEach(group.favorites) { favorite in
                                    favoriteLink(favorite, machineID: group.machineID)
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

    private func isExpanded(_ machineID: UUID) -> Binding<Bool> {
        ExpandedGroups.binding($expandedFavoriteGroups, id: machineID.uuidString)
    }

    /// Opens the favorite's place, then the folders down to it.
    private func favoriteLink(_ favorite: FavoriteFolder, machineID: UUID, nested: Bool = false) -> some View {
        NavigationLink(value: FilesPlace(machineID: machineID, placeID: favorite.placeID, stackOffset: 0, openPath: favorite.path)) {
            FolderLinkLabel(name: favorite.name, isTile: effectiveLayout == .tiles) {
                Image(systemName: "folder")
                    .font(.system(size: 16))
                    .foregroundStyle(.tint)
                    .frame(width: 24)
            }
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

/// How the folders picked from the Files app are shown as a group.
enum FilesAppGroup {
    static let title = "Files App"
    static let icon = ConnectionIcon.symbol(name: "iphone", color: .gray)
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

/// A folder on the Files tab: a favorite, or one picked from the Files app.
private struct FolderLinkLabel<Icon: View>: View {
    let name: String
    let isTile: Bool
    @ViewBuilder let icon: Icon

    var body: some View {
        if isTile {
            VStack(alignment: .leading, spacing: 8) {
                icon
                    .accessibilityHidden(true)
                Text(name)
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
                    .accessibilityHidden(true)
                Text(name)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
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
