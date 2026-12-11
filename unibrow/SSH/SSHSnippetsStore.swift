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
    func addFolder(named name: String) -> SnippetFolder {
        let folder = SnippetFolder(name: name)
        folders.append(folder)
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folder
    }

    func renameFolder(_ folder: SnippetFolder, to name: String) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[index].name = name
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
