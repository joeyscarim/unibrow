import SwiftUI

/// Settings → Snippets: every snippet and folder, with which machine each
/// folder shows on. Double-click a snippet to change it.
struct SnippetsSettings: View {
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @EnvironmentObject private var app: AppModel

    /// The selected snippet.
    @State private var selection: UUID?
    @State private var snippetDraft: SnippetDraft?
    @State private var folderDraft: SnippetFolderDraft?
    @State private var snippetToDelete: SSHSnippet?
    @State private var folderToDelete: SnippetFolder?

    private var selected: SSHSnippet? {
        snippet(withID: selection)
    }

    private func snippet(withID id: UUID?) -> SSHSnippet? {
        guard let id else { return nil }
        return snippets.snippets.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            if snippets.snippets.isEmpty, snippets.folders.isEmpty {
                ContentUnavailableView {
                    Label("No Snippets Yet", systemImage: "curlybraces")
                } description: {
                    Text("Save commands you run often, then choose one from a terminal's Snippets menu to type it. A backup from the iPhone brings its snippets over.")
                } actions: {
                    Button("New Snippet…") { snippetDraft = SnippetDraft() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
            Divider()
            bar
        }
        .sheet(item: $snippetDraft) { draft in
            SnippetEditor(draft: draft)
        }
        .sheet(item: $folderDraft) { draft in
            SnippetFolderEditor(draft: draft)
        }
        .confirmationDialog(
            "Delete “\(snippetToDelete?.menuTitle ?? "")”?",
            isPresented: Binding(get: { snippetToDelete != nil }, set: { if !$0 { snippetToDelete = nil } }),
            presenting: snippetToDelete
        ) { snippet in
            Button("Delete Snippet", role: .destructive) {
                snippets.delete(snippet)
                if selection == snippet.id { selection = nil }
            }
        } message: { _ in
            Text("The snippet is removed from Unibrow on this Mac. This can't be undone.")
        }
        .confirmationDialog(
            "Delete the folder “\(folderToDelete?.displayName ?? "")”?",
            isPresented: Binding(get: { folderToDelete != nil }, set: { if !$0 { folderToDelete = nil } }),
            presenting: folderToDelete
        ) { folder in
            Button("Delete Folder", role: .destructive) { snippets.deleteFolder(folder) }
        } message: { folder in
            Text(snippets.snippets(in: folder.id).isEmpty
                 ? "The folder is empty."
                 : "Its snippets are kept: they move out of the folder, and show in every machine's terminal.")
        }
    }

    // MARK: List

    private var list: some View {
        List(selection: $selection) {
            let loose = snippets.snippets(in: nil)
            if !loose.isEmpty {
                Section {
                    ForEach(loose) { snippet in
                        row(snippet)
                    }
                } header: {
                    if !snippets.folders.isEmpty {
                        header("No Folder", scope: "All Machines")
                    }
                }
            }
            ForEach(snippets.folders) { folder in
                Section {
                    let inside = snippets.snippets(in: folder.id)
                    if inside.isEmpty {
                        Text("No snippets in this folder")
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    ForEach(inside) { snippet in
                        row(snippet)
                    }
                } header: {
                    HStack(spacing: 6) {
                        header(folder.displayName, scope: app.snippetScopeName(folder.machineID))
                        Spacer()
                        Menu {
                            Button("New Snippet in This Folder…") { snippetDraft = SnippetDraft(folderID: folder.id) }
                            Button("Edit Folder…") { folderDraft = SnippetFolderDraft(editing: folder) }
                            Divider()
                            Button("Delete Folder…", role: .destructive) { folderToDelete = folder }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("\(folder.name) Options")
                    }
                }
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let snippet = snippet(withID: ids.first) {
                Button("Edit…") { snippetDraft = SnippetDraft(editing: snippet) }
                Button(snippet.isQuickAction ? "Remove from Quick Actions" : "Make a Quick Action") {
                    snippets.setQuickAction(snippet, !snippet.isQuickAction)
                }
                if !snippets.folders.isEmpty {
                    Menu("Move to Folder") {
                        if snippet.folderID != nil {
                            Button("No Folder") { snippets.move(snippet, to: nil) }
                        }
                        ForEach(snippets.folders.filter { $0.id != snippet.folderID }) { folder in
                            Button(folder.displayName) { snippets.move(snippet, to: folder.id) }
                        }
                    }
                }
                Divider()
                Button("Delete…", role: .destructive) { snippetToDelete = snippet }
            }
        } primaryAction: { ids in
            // A double-click, or Return.
            if let snippet = snippet(withID: ids.first) { snippetDraft = SnippetDraft(editing: snippet) }
        }
        .onDeleteCommand {
            if let selected { snippetToDelete = selected }
        }
    }

    /// A section's name, with which machines its snippets show on.
    private func header(_ name: String, scope: String) -> some View {
        HStack(spacing: 6) {
            Text(name)
            Text(scope)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
        }
    }

    private func row(_ snippet: SSHSnippet) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(snippet.menuTitle)
                    .lineLimit(1)
                if !snippet.name.isEmpty {
                    Text(snippet.command)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if snippet.isQuickAction {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(.orange)
                    .help("A quick action")
                    .accessibilityLabel("Quick action")
            }
            if !snippet.runImmediately {
                Image(systemName: "character.cursor.ibeam")
                    .foregroundStyle(.secondary)
                    .help("Typed without pressing Return")
                    .accessibilityLabel("Types without running")
            }
        }
        .padding(.vertical, 2)
        .tag(snippet.id)
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 8) {
            Menu {
                Button("New Snippet…") { snippetDraft = SnippetDraft(folderID: selected?.folderID) }
                Button("New Folder…") { folderDraft = SnippetFolderDraft() }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Add a snippet or a folder")

            Spacer()

            Button("Edit…") {
                if let selected { snippetDraft = SnippetDraft(editing: selected) }
            }
            .disabled(selected == nil)
            Button("Delete…") {
                if let selected { snippetToDelete = selected }
            }
            .disabled(selected == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
