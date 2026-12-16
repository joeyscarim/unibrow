import SwiftUI

/// Settings → Files → Favorites: every starred folder, grouped by machine like
/// on the Files tab. Tap one to rename it, drag to reorder, swipe to remove.
/// Favorites whose machine or share is gone are listed last so they can be
/// cleaned up.
struct FavoritesSettingsView: View {
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var filesAppFolders: FilesAppFoldersStore

    @State private var renaming: FavoriteFolder?
    @State private var newName = ""
    @State private var showingRemoveUnavailable = false

    var body: some View {
        content
            .navigationTitle("Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !favoritesStore.favorites.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        EditButton()
                    }
                }
            }
            .alert("Rename Favorite", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $newName)
                Button("Rename") {
                    if let renaming {
                        favoritesStore.rename(renaming, to: newName)
                    }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Only changes the name shown in Files, not the folder's name on the machine.")
            }
            .confirmationDialog(
                "Remove Unavailable Favorites?",
                isPresented: $showingRemoveUnavailable,
                titleVisibility: .visible
            ) {
                Button("Remove All", role: .destructive) {
                    favoritesStore.remove(unavailable)
                }
                Button("Cancel", role: .cancel) { }
            }
    }

    // MARK: Groups

    private struct FavoriteGroup: Identifiable {
        let id: UUID
        let title: String
        let favorites: [FavoriteFolder]
    }

    /// Favorites that show in Files, grouped by machine in the machines'
    /// order, then the Files App folders. Same grouping as the Files tab.
    private var groups: [FavoriteGroup] {
        var groups = machinesStore.machines.compactMap { machine -> FavoriteGroup? in
            let favorites = favoritesStore.favorites.filter {
                $0.machineID == machine.id && machine.place(withID: $0.placeID) != nil
            }
            return favorites.isEmpty ? nil : FavoriteGroup(id: machine.id, title: machine.name, favorites: favorites)
        }
        let filesApp = favoritesStore.favorites.filter {
            $0.machineID == FilesAppFolder.machineID && filesAppFolders.folder(withPlaceID: $0.placeID) != nil
        }
        if !filesApp.isEmpty {
            groups.append(FavoriteGroup(id: FilesAppFolder.machineID, title: FilesAppGroup.title, favorites: filesApp))
        }
        return groups
    }

    /// Favorites Files doesn't show: their machine, share or Files App folder
    /// was removed, or the machine no longer uses SFTP in Files.
    private var unavailable: [FavoriteFolder] {
        favoritesStore.favorites.filter { location(of: $0) == nil }
    }

    // MARK: List

    @ViewBuilder
    private var content: some View {
        if favoritesStore.favorites.isEmpty {
            ContentUnavailableView {
                Label("No Favorites", systemImage: "star")
            } description: {
                Text("Tap the star at the top of a folder in Files, or long-press a folder and choose Add to Favorites.")
            }
        } else {
            List {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.favorites) { favorite in
                            favoriteRow(favorite)
                        }
                        .onMove { source, destination in
                            favoritesStore.move(in: group.favorites, fromOffsets: source, toOffset: destination)
                        }
                    }
                }

                let unavailable = unavailable
                if !unavailable.isEmpty {
                    Section {
                        ForEach(unavailable) { favorite in
                            favoriteRow(favorite)
                        }
                        Button(role: .destructive) {
                            showingRemoveUnavailable = true
                        } label: {
                            Label("Remove All Unavailable", systemImage: "trash")
                        }
                    } header: {
                        Text("Unavailable")
                    } footer: {
                        Text("These don't show in Files because their machine, share or folder was removed, or the machine no longer browses over SFTP.")
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func favoriteRow(_ favorite: FavoriteFolder) -> some View {
        let location = location(of: favorite)

        return Button {
            newName = favorite.name
            renaming = favorite
        } label: {
            HStack(spacing: 12) {
                Image(systemName: location == nil ? "folder.badge.questionmark" : "folder")
                    .font(.system(size: 16))
                    .foregroundStyle(location == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(favorite.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)

                    Text(location ?? unavailableDescription(of: favorite))
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .contentShape(Rectangle())
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                favoritesStore.remove(favorite)
            } label: {
                Label("Remove", systemImage: "star.slash")
            }
        }
        .contextMenu {
            Button {
                newName = favorite.name
                renaming = favorite
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button(role: .destructive) {
                favoritesStore.remove(favorite)
            } label: {
                Label("Remove from Favorites", systemImage: "star.slash")
            }
        }
    }

    // MARK: Locations

    /// Where the favorite is, e.g. "media/Movies/Kids" or "/home/me/Games".
    /// nil when Files can't open it any more.
    private func location(of favorite: FavoriteFolder) -> String? {
        if favorite.machineID == FilesAppFolder.machineID {
            guard let folder = filesAppFolders.folder(withPlaceID: favorite.placeID) else { return nil }
            return Self.join(folder.name, favorite.path)
        }
        guard let machine = machinesStore.machine(withID: favorite.machineID),
              let place = machine.place(withID: favorite.placeID) else { return nil }
        switch place {
        case .share(let share):
            return Self.join(share.name, favorite.path)
        case .sftp:
            return favorite.path.isEmpty ? place.title : favorite.path
        }
    }

    private func unavailableDescription(of favorite: FavoriteFolder) -> String {
        if favorite.machineID == FilesAppFolder.machineID {
            return "Files App folder removed"
        }
        guard let machine = machinesStore.machine(withID: favorite.machineID) else {
            return "Machine removed"
        }
        return "Not in Files on \(machine.name)"
    }

    private static func join(_ root: String, _ path: String) -> String {
        let trimmed = FavoriteFolder.normalized(path)
        return trimmed.isEmpty ? root : root + "/" + trimmed
    }
}

#Preview {
    NavigationStack {
        FavoritesSettingsView()
            .environmentObject(FavoriteFoldersStore())
            .environmentObject(MachinesStore())
            .environmentObject(FilesAppFoldersStore())
    }
}
