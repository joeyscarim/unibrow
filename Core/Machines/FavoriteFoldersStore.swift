import Foundation
import Combine

/// A folder starred in Files: a path in one place (share or SFTP) on one machine.
struct FavoriteFolder: Identifiable, Codable, Hashable {
    let id: UUID
    let machineID: UUID
    /// `Machine.placeID(of:)`.
    let placeID: String
    /// As the file system gives it, e.g. "/home/me/Games" or "Movies/Kids".
    let path: String
    var name: String

    init(id: UUID = UUID(), machineID: UUID, placeID: String, path: String, name: String) {
        self.id = id
        self.machineID = machineID
        self.placeID = placeID
        self.path = path
        self.name = name
    }

    /// Whether this is the folder at `path` in that place. Ignores leading and
    /// trailing slashes, which SMB and SFTP write differently.
    func matches(machineID: UUID, placeID: String, path: String) -> Bool {
        self.machineID == machineID
            && self.placeID == placeID
            && Self.normalized(self.path) == Self.normalized(path)
    }

    static func normalized(_ path: String) -> String {
        path.split(separator: "/").joined(separator: "/")
    }
}

/// Folders starred in Files, listed on the Files tab to jump straight back in.
@MainActor
final class FavoriteFoldersStore: ObservableObject {
    static let storageKey = "favorite_folders"

    @Published private(set) var favorites: [FavoriteFolder] = [] {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([FavoriteFolder].self, from: data) {
            favorites = saved
        }
    }

    func favorite(machineID: UUID, placeID: String, path: String) -> FavoriteFolder? {
        favorites.first { $0.matches(machineID: machineID, placeID: placeID, path: path) }
    }

    /// Stars the folder, or unstars it if it's already a favorite.
    func toggle(machineID: UUID, placeID: String, path: String, name: String) {
        if let existing = favorite(machineID: machineID, placeID: placeID, path: path) {
            remove(existing)
        } else {
            favorites.append(FavoriteFolder(machineID: machineID, placeID: placeID, path: path, name: name))
        }
    }

    func remove(_ favorite: FavoriteFolder) {
        favorites.removeAll { $0.id == favorite.id }
    }

    func remove(_ toRemove: [FavoriteFolder]) {
        let ids = Set(toRemove.map(\.id))
        favorites.removeAll { ids.contains($0.id) }
    }

    /// Changes the name shown in Files. The folder itself keeps its name.
    func rename(_ favorite: FavoriteFolder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = favorites.firstIndex(where: { $0.id == favorite.id }) else { return }
        favorites[index].name = trimmed
    }

    /// Reorders the favorites in one group (`group`, in their current order),
    /// leaving every other favorite where it is.
    func move(in group: [FavoriteFolder], fromOffsets source: IndexSet, toOffset destination: Int) {
        // Same as SwiftUI's `move(fromOffsets:toOffset:)`, which needs SwiftUI.
        var reordered = group.map(\.id)
        let moving = source.map { reordered[$0] }
        for index in source.reversed() { reordered.remove(at: index) }
        let insertAt = destination - source.filter { $0 < destination }.count
        reordered.insert(contentsOf: moving, at: insertAt)

        let groupIDs = Set(reordered)
        let byID = Dictionary(uniqueKeysWithValues: favorites.map { ($0.id, $0) })
        let slots = favorites.indices.filter { groupIDs.contains(favorites[$0].id) }
        guard slots.count == reordered.count else { return }

        var all = favorites
        for (slot, id) in zip(slots, reordered) {
            if let favorite = byID[id] { all[slot] = favorite }
        }
        favorites = all
    }

    /// Adds favorites from a backup, skipping any already here (same ID or
    /// same folder). Returns how many were added.
    @discardableResult
    func restore(_ restored: [FavoriteFolder]) -> Int {
        var added = 0
        var all = favorites
        for favorite in restored {
            let exists = all.contains {
                $0.id == favorite.id
                    || $0.matches(machineID: favorite.machineID, placeID: favorite.placeID, path: favorite.path)
            }
            if !exists {
                all.append(favorite)
                added += 1
            }
        }
        if added > 0 { favorites = all }
        return added
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(favorites) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
