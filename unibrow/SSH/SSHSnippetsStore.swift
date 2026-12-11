import Foundation
import Combine
import SwiftUI

@MainActor
final class SSHSnippetsStore: ObservableObject {
    @Published private(set) var snippets: [SSHSnippet] = [] {
        didSet {
            save()
        }
    }

    private let storageKey = "ssh_snippets"

    init() {
        load()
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

    func delete(at offsets: IndexSet) {
        snippets.remove(atOffsets: offsets)
    }

    func move(from source: IndexSet, to destination: Int) {
        snippets.move(fromOffsets: source, toOffset: destination)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snippets) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private func load() {
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode([SSHSnippet].self, from: data)
        else {
            snippets = []
            return
        }

        snippets = decoded
    }
}
