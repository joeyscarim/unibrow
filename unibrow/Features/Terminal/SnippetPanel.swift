import SwiftUI

/// Actions the snippets panel hands back to the session screen, which owns the
/// sheets and alerts (the panel lives in the keyboard area, where it can't present them).
struct SnippetPanelActions {
    var run: (SSHSnippet) -> Void
    var addSnippet: (_ folderID: UUID?) -> Void
    var editSnippet: (SSHSnippet) -> Void
    var addFolder: () -> Void
    var editFolder: (SnippetFolder) -> Void
}

/// Shown in place of the keyboard: folders and snippets, tap one to run it.
struct SnippetPanel: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @Environment(\.appTheme) private var theme

    /// The machine this terminal is connected to: the panel shows its folders,
    /// the folders for every machine, and the snippets outside any folder.
    let machineID: UUID
    let actions: SnippetPanelActions

    @State private var openFolderID: UUID?

    private var openFolder: SnippetFolder? {
        snippetsStore.folder(withID: openFolderID)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(theme.terminalForeground.opacity(0.12))
            content
        }
        .background(theme.terminalBarBackground)
        .environment(\.colorScheme, theme.isDarkTerminal ? .dark : .light)
        .onChange(of: snippetsStore.folders) { _, folders in
            // The open folder was deleted, or moved to another machine; go back
            // to the top level.
            if let openFolderID, !folders.contains(where: { $0.id == openFolderID && $0.shows(onMachine: machineID) }) {
                self.openFolderID = nil
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if let openFolder {
                Button {
                    openFolderID = nil
                } label: {
                    Image(systemName: "chevron.left")
                        .fontWeight(.semibold)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("All Snippets")

                Text(openFolder.displayName)
                    .font(.headline)
                    .lineLimit(1)
            } else {
                Text("Snippets")
                    .font(.headline)
            }

            Spacer()

            Menu {
                Button {
                    actions.addSnippet(openFolderID)
                } label: {
                    Label("New Snippet", systemImage: "curlybraces")
                }

                if openFolder == nil {
                    Button {
                        actions.addFolder()
                    } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .fontWeight(.semibold)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Add")
        }
        .foregroundStyle(theme.terminalForeground)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: List

    /// Set explicitly: hosted in the keyboard area, the list gets no side
    /// margins of its own, and rows would touch the screen's edges.
    private static let rowInsets = EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)

    @ViewBuilder
    private var content: some View {
        let folders = openFolderID == nil ? snippetsStore.folders(onMachine: machineID) : []
        let snippets = snippetsStore.snippets(in: openFolderID)

        if folders.isEmpty && snippets.isEmpty {
            emptyState
        } else {
            List {
                ForEach(folders) { folder in
                    folderRow(folder)
                }
                ForEach(snippets) { snippet in
                    snippetRow(snippet)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "curlybraces")
                .font(.title)
            Text(openFolderID == nil ? "No snippets yet" : "This folder is empty")
                .font(.subheadline)
            Button("New Snippet") {
                actions.addSnippet(openFolderID)
            }
            .buttonStyle(.bordered)
        }
        .foregroundStyle(theme.terminalForeground.opacity(0.7))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folderRow(_ folder: SnippetFolder) -> some View {
        Button {
            openFolderID = folder.id
        } label: {
            HStack(spacing: 12) {
                FolderIcon(folder: folder)
                    .frame(width: 36)

                Text(folder.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                Spacer()

                Text("\(snippetsStore.snippets(in: folder.id).count)")
                    .foregroundStyle(theme.terminalForeground.opacity(0.6))
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.terminalForeground.opacity(0.5))
            }
            .foregroundStyle(theme.terminalForeground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(Self.rowInsets)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(theme.terminalForeground.opacity(0.12))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                snippetsStore.deleteFolder(folder)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                actions.editFolder(folder)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.gray)
        }
        .contextMenu {
            Button {
                actions.editFolder(folder)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) {
                snippetsStore.deleteFolder(folder)
            } label: {
                Label("Delete Folder", systemImage: "trash")
            }
        }
    }

    private func quickActionButton(for snippet: SSHSnippet) -> some View {
        Button {
            snippetsStore.setQuickAction(snippet, !snippet.isQuickAction)
        } label: {
            Label(
                snippet.isQuickAction ? "Remove Quick Action" : "Make Quick Action",
                systemImage: snippet.isQuickAction ? "bolt.slash" : "bolt"
            )
        }
    }

    private func snippetRow(_ snippet: SSHSnippet) -> some View {
        Button {
            actions.run(snippet)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "curlybraces")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(
                        theme.terminalForeground.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(snippet.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if !snippet.name.isEmpty {
                        Text(snippet.command)
                            .font(.footnote.monospaced())
                            .foregroundStyle(theme.terminalForeground.opacity(0.6))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                if snippet.isQuickAction {
                    Image(systemName: "bolt.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Quick action")
                }

                if !snippet.runImmediately {
                    Image(systemName: "character.cursor.ibeam")
                        .font(.footnote)
                        .foregroundStyle(theme.terminalForeground.opacity(0.5))
                        .accessibilityLabel("Types without running")
                }
            }
            .foregroundStyle(theme.terminalForeground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(Self.rowInsets)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(theme.terminalForeground.opacity(0.12))
        .swipeActions(edge: .leading) {
            quickActionButton(for: snippet)
                .tint(.orange)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                snippetsStore.delete(snippet)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                actions.editSnippet(snippet)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.gray)
        }
        .contextMenu {
            Button {
                actions.run(snippet)
            } label: {
                Label(snippet.runImmediately ? "Run" : "Type", systemImage: "play")
            }
            Button {
                actions.editSnippet(snippet)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            quickActionButton(for: snippet)
            moveMenu(for: snippet)
            Button(role: .destructive) {
                snippetsStore.delete(snippet)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        } preview: {
            Text(snippet.command)
                .font(.callout.monospaced())
                .padding()
        }
    }

    @ViewBuilder
    private func moveMenu(for snippet: SSHSnippet) -> some View {
        // Only folders this terminal shows, so the snippet doesn't vanish.
        let folders = snippetsStore.folders(onMachine: machineID)
        if !folders.isEmpty {
            Menu {
                if snippet.folderID != nil {
                    Button("No Folder") {
                        snippetsStore.move(snippet, to: nil)
                    }
                }
                ForEach(folders.filter { $0.id != snippet.folderID }) { folder in
                    Button(folder.displayName) {
                        snippetsStore.move(snippet, to: folder.id)
                    }
                }
            } label: {
                Label("Move to Folder", systemImage: "folder")
            }
        }
    }
}

/// A folder's emoji, or the folder icon if it has none.
private struct FolderIcon: View {
    let folder: SnippetFolder

    var body: some View {
        if let emoji = folder.emoji {
            Text(emoji)
                .font(.title2)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "folder.fill")
                .foregroundStyle(.tint)
        }
    }
}
