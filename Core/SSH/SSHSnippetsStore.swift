import Foundation
import Combine
import SwiftUI

/// The saved snippets and their folders, kept in UserDefaults. Both apps have
/// one; they don't sync, but a backup from the iPhone brings its snippets to
/// the Mac.
@MainActor
final class SSHSnippetsStore: ObservableObject {
    @Published private(set) var snippets: [SSHSnippet] = [] {
        didSet {
            save(snippets, forKey: snippetsKey)
            didSave()
        }
    }

    @Published private(set) var folders: [SnippetFolder] = [] {
        didSet {
            save(folders, forKey: foldersKey)
            didSave()
        }
    }

    private let defaults: UserDefaults
    /// Called after every save. The iPhone tells Siri and Shortcuts, which
    /// suggest quick actions by name.
    private let didSave: @MainActor () -> Void
    private let snippetsKey = SSHSnippetsStore.snippetsStorageKey
    private let foldersKey = SSHSnippetsStore.foldersStorageKey
    private nonisolated static let snippetsStorageKey = "ssh_snippets"
    private nonisolated static let foldersStorageKey = "ssh_snippet_folders"

    /// The saved snippets and folders, read without making a store (and
    /// without saving anything back), for Shortcuts.
    nonisolated static func saved() -> (snippets: [SSHSnippet], folders: [SnippetFolder]) {
        func load<T: Decodable>(_ key: String) -> [T] {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let decoded = try? JSONDecoder().decode([T].self, from: data) else { return [] }
            return decoded
        }
        return (load(snippetsStorageKey), load(foldersStorageKey))
    }

    /// - Parameter defaults: Where they're kept. The tests hand it a store of their own.
    init(defaults: UserDefaults = .standard, didSave: @escaping @MainActor () -> Void = {}) {
        self.defaults = defaults
        self.didSave = didSave
        // Read before loading: assigning `snippets` saves them, which drops
        // the old per-snippet machines.
        let oldScopes = Self.oldSnippetScopes(forKey: snippetsKey, in: defaults)
        snippets = load(forKey: snippetsKey)
        folders = load(forKey: foldersKey)
        moveMachineFromSnippetsToFolders(oldScopes)
    }

    // MARK: Machines on folders, not snippets

    /// For a short while each snippet could be limited to a machine; now
    /// folders are. This is where those snippets were and which machine they had.
    private struct OldScope: Decodable {
        let folderID: UUID?
        let machineID: UUID?
    }

    private static func oldSnippetScopes(forKey key: String, in defaults: UserDefaults) -> [OldScope] {
        guard let data = defaults.data(forKey: key),
              let old = try? JSONDecoder().decode([OldScope].self, from: data),
              old.contains(where: { $0.machineID != nil })
        else { return [] }
        return old
    }

    /// A folder takes the machine when all of its snippets had the same one.
    /// Otherwise the snippets show everywhere again. Saving drops the old
    /// field, so this only does anything once.
    private func moveMachineFromSnippetsToFolders(_ old: [OldScope]) {
        guard !old.isEmpty else { return }
        folders = folders.map { folder in
            var folder = folder
            let machines = Set(old.filter { $0.folderID == folder.id }.map(\.machineID))
            if folder.machineID == nil, machines.count == 1, let only = machines.first, let only {
                folder.machineID = only
            }
            return folder
        }
        // Re-save the snippets without the old field.
        snippets = snippets
    }

    // MARK: Snippets

    func snippets(in folderID: UUID?) -> [SSHSnippet] {
        snippets.filter { $0.folderID == folderID }
    }

    /// The folders that show in one machine's terminal: its own and the ones
    /// for every machine.
    func folders(onMachine machineID: UUID) -> [SnippetFolder] {
        folders.filter { $0.shows(onMachine: machineID) }
    }

    func add(_ snippet: SSHSnippet) {
        snippets.append(snippet)
    }

    func update(_ snippet: SSHSnippet) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
        snippets[index] = snippet
    }

    func delete(_ snippet: SSHSnippet) {
        snippets.removeAll { $0.id == snippet.id }
    }

    /// Snippets marked as quick actions, for the Terminal tab.
    var quickActions: [SSHSnippet] {
        snippets.filter(\.isQuickAction)
    }

    func setQuickAction(_ snippet: SSHSnippet, _ isQuickAction: Bool) {
        var changed = snippet
        changed.isQuickAction = isQuickAction
        update(changed)
    }

    func move(_ snippet: SSHSnippet, to folderID: UUID?) {
        var moved = snippet
        moved.folderID = folderID
        update(moved)
    }

    // MARK: Folders

    func folder(withID id: UUID?) -> SnippetFolder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    @discardableResult
    func addFolder(named name: String, emoji: String? = nil, machineID: UUID? = nil) -> SnippetFolder {
        let folder = SnippetFolder(name: name, emoji: emoji, machineID: machineID)
        folders.append(folder)
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folder
    }

    /// Saves a changed name, emoji or machine.
    func updateFolder(_ folder: SnippetFolder) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[index] = folder
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Deletes the folder; its snippets move to the top level rather than being lost.
    func deleteFolder(_ folder: SnippetFolder) {
        snippets = snippets.map { snippet in
            var snippet = snippet
            if snippet.folderID == folder.id { snippet.folderID = nil }
            return snippet
        }
        folders.removeAll { $0.id == folder.id }
    }

    // MARK: Backup

    /// Adds folders and snippets from a backup, skipping any already here.
    /// Returns how many snippets were added.
    @discardableResult
    func restore(snippets restoredSnippets: [SSHSnippet], folders restoredFolders: [SnippetFolder]) -> Int {
        let existingFolders = Set(folders.map(\.id))
        let newFolders = restoredFolders.filter { !existingFolders.contains($0.id) }
        if !newFolders.isEmpty {
            folders = (folders + newFolders)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        let folderIDs = Set(folders.map(\.id))
        let existingSnippets = Set(snippets.map(\.id))
        let newSnippets = restoredSnippets
            .filter { !existingSnippets.contains($0.id) }
            .map { snippet in
                // A snippet whose folder isn't in the backup goes to the top level.
                var snippet = snippet
                if let folderID = snippet.folderID, !folderIDs.contains(folderID) { snippet.folderID = nil }
                return snippet
            }
        if !newSnippets.isEmpty { snippets.append(contentsOf: newSnippets) }
        return newSnippets.count
    }

    // MARK: Persistence

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private func load<T: Decodable>(forKey key: String) -> [T] {
        guard
            let data = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode([T].self, from: data)
        else { return [] }
        return decoded
    }
}
