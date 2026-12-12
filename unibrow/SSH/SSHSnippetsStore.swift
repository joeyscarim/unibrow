import Foundation
import Combine
import SwiftUI

@MainActor
final class SSHSnippetsStore: ObservableObject {
    @Published private(set) var snippets: [SSHSnippet] = [] {
        didSet { save(snippets, forKey: snippetsKey) }
    }

    @Published private(set) var folders: [SnippetFolder] = [] {
        didSet { save(folders, forKey: foldersKey) }
    }

    private let snippetsKey = "ssh_snippets"
    private let foldersKey = "ssh_snippet_folders"

    init() {
        snippets = load(forKey: snippetsKey)
        folders = load(forKey: foldersKey)
    }

    // MARK: Snippets

    func snippets(in folderID: UUID?) -> [SSHSnippet] {
        snippets.filter { $0.folderID == folderID }
    }

    /// The snippets in a folder that show on one machine: its own plus the ones for every machine.
    func snippets(in folderID: UUID?, onMachine machineID: UUID) -> [SSHSnippet] {
        snippets.filter { $0.folderID == folderID && $0.shows(onMachine: machineID) }
    }

    /// The folders to list on one machine. A folder whose snippets all belong to
    /// other machines is hidden; an empty folder still shows so it can be filled.
    func folders(onMachine machineID: UUID) -> [SnippetFolder] {
        folders.filter { folder in
            let contents = snippets(in: folder.id)
            return contents.isEmpty || contents.contains { $0.shows(onMachine: machineID) }
        }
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
    func addFolder(named name: String, emoji: String? = nil) -> SnippetFolder {
        let folder = SnippetFolder(name: name, emoji: emoji)
        folders.append(folder)
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folder
    }

    /// Saves a changed name or emoji.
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
        UserDefaults.standard.set(data, forKey: key)
    }

    private func load<T: Decodable>(forKey key: String) -> [T] {
        guard
            let data = UserDefaults.standard.data(forKey: key),
            let decoded = try? JSONDecoder().decode([T].self, from: data)
        else { return [] }
        return decoded
    }
}
