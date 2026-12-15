import SwiftUI

/// Settings → Snippets: every snippet and folder in one place, with
/// which machine each folder shows on. Tap a snippet to edit it.
struct SnippetsSettingsView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @EnvironmentObject private var machinesStore: MachinesStore

    /// nil lists every snippet; a machine ID lists only what that machine's terminal shows.
    @State private var filterMachineID: UUID?
    @State private var editor: SnippetEditor?
    @State private var folderEditor: FolderEditor?

    private var filterMachine: Machine? {
        filterMachineID.flatMap { machinesStore.machine(withID: $0) }
    }

    /// Machines to filter by: the ones that open in Terminal.
    private var terminalMachines: [Machine] {
        machinesStore.machines.filter(\.appearsInTerminal)
    }

    private func visibleSnippets(in folderID: UUID?) -> [SSHSnippet] {
        snippetsStore.snippets(in: folderID)
    }

    /// Every folder, or with a machine filter on, the folders that machine's terminal shows.
    private var visibleFolders: [SnippetFolder] {
        guard let filterMachineID else { return snippetsStore.folders }
        return snippetsStore.folders(onMachine: filterMachineID)
    }

    var body: some View {
        content
            .navigationTitle("Snippets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    filterMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    addMenu
                }
            }
            .sheet(item: $editor) { editor in
                NavigationStack {
                    switch editor {
                    case .new(let folderID):
                        EditSnippetView(folderID: folderID)
                    case .edit(let snippet):
                        EditSnippetView(snippetToEdit: snippet)
                    }
                }
            }
            .sheet(item: $folderEditor) { folderEditor in
                NavigationStack {
                    switch folderEditor {
                    case .new:
                        EditSnippetFolderView(machineID: filterMachineID)
                    case .edit(let folder):
                        EditSnippetFolderView(folderToEdit: folder)
                    }
                }
            }
            .onChange(of: machinesStore.machines) { _, machines in
                // The filtered machine was deleted; go back to everything.
                if let filterMachineID, !machines.contains(where: { $0.id == filterMachineID }) {
                    self.filterMachineID = nil
                }
            }
    }

    // MARK: List

    @ViewBuilder
    private var content: some View {
        let topLevel = visibleSnippets(in: nil)
        let folders = visibleFolders

        if topLevel.isEmpty && folders.isEmpty {
            emptyState
        } else {
            List {
                if !topLevel.isEmpty {
                    Section {
                        ForEach(topLevel) { snippet in
                            snippetRow(snippet)
                        }
                    } header: {
                        if !snippetsStore.folders.isEmpty {
                            HStack(spacing: 6) {
                                Text("No Folder")
                                CapsuleTag(text: "All Machines")
                                    .textCase(nil)
                                    .fixedSize()
                            }
                        }
                    }
                }

                ForEach(folders) { folder in
                    folderSection(folder)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let filterMachine {
            ContentUnavailableView {
                Label("No Snippets", systemImage: "curlybraces")
            } description: {
                Text("Nothing shows in \(filterMachine.name)'s terminal yet.")
            } actions: {
                Button("Show All Snippets") {
                    filterMachineID = nil
                }
            }
        } else {
            ContentUnavailableView {
                Label("No Snippets", systemImage: "curlybraces")
            } description: {
                Text("Save commands you run often, then tap one in a terminal's snippets panel to run it.")
            } actions: {
                Button("New Snippet") {
                    editor = .new(folderID: nil)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func folderSection(_ folder: SnippetFolder) -> some View {
        let snippets = visibleSnippets(in: folder.id)

        return Section {
            if snippets.isEmpty {
                Text("No snippets in this folder")
                    .foregroundStyle(.secondary)
            }
            ForEach(snippets) { snippet in
                snippetRow(snippet)
            }
        } header: {
            HStack(spacing: 6) {
                Text(folder.displayName)
                CapsuleTag(text: machinesStore.snippetScopeName(folder.machineID))
                    .textCase(nil)
                    .fixedSize()
                Spacer()
                Menu {
                    Button {
                        editor = .new(folderID: folder.id)
                    } label: {
                        Label("New Snippet", systemImage: "plus")
                    }
                    Button {
                        folderEditor = .edit(folder)
                    } label: {
                        Label("Edit Folder", systemImage: "pencil")
                    }
                    Menu {
                        SnippetScopePicker(machineID: scopeBinding(for: folder))
                    } label: {
                        Label("Show On", systemImage: "externaldrive")
                    }
                    Button(role: .destructive) {
                        snippetsStore.deleteFolder(folder)
                    } label: {
                        Label("Delete Folder", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                }
                .accessibilityLabel("\(folder.name) Options")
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
            editor = .edit(snippet)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(snippet.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)

                    if !snippet.name.isEmpty {
                        Text(snippet.command)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color.secondary)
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
                        .foregroundStyle(Color.secondary)
                        .accessibilityLabel("Types without running")
                }
            }
            .contentShape(Rectangle())
        }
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
        }
        .contextMenu {
            Button {
                editor = .edit(snippet)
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

    // MARK: Menus

    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $filterMachineID) {
                Text("All Snippets").tag(UUID?.none)
                if !terminalMachines.isEmpty {
                    Section("What a Machine Shows") {
                        ForEach(terminalMachines) { machine in
                            Text(machine.name).tag(UUID?.some(machine.id))
                        }
                    }
                }
            }
        } label: {
            Image(systemName: filterMachineID == nil
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Filter by Machine")
    }

    private var addMenu: some View {
        Menu {
            Button {
                editor = .new(folderID: nil)
            } label: {
                Label("New Snippet", systemImage: "curlybraces")
            }
            Button {
                folderEditor = .new
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add")
    }

    private func scopeBinding(for folder: SnippetFolder) -> Binding<UUID?> {
        Binding {
            folder.machineID
        } set: { machineID in
            var changed = folder
            changed.machineID = machineID
            snippetsStore.updateFolder(changed)
        }
    }

    @ViewBuilder
    private func moveMenu(for snippet: SSHSnippet) -> some View {
        if !snippetsStore.folders.isEmpty {
            Menu {
                if snippet.folderID != nil {
                    Button("No Folder") {
                        snippetsStore.move(snippet, to: nil)
                    }
                }
                ForEach(snippetsStore.folders.filter { $0.id != snippet.folderID }) { folder in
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

/// The snippet sheet: a new snippet (optionally in a folder) or an existing one.
private enum SnippetEditor: Identifiable {
    case new(folderID: UUID?)
    case edit(SSHSnippet)

    var id: String {
        switch self {
        case .new(let folderID): "new-\(folderID?.uuidString ?? "top")"
        case .edit(let snippet): snippet.id.uuidString
        }
    }
}

/// The folder sheet: a new folder or an existing one.
private enum FolderEditor: Identifiable {
    case new
    case edit(SnippetFolder)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let folder): folder.id.uuidString
        }
    }
}

#Preview {
    NavigationStack {
        SnippetsSettingsView()
            .environmentObject(SSHSnippetsStore())
            .environmentObject(MachinesStore())
    }
}
