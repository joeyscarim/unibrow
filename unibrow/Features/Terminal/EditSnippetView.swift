import SwiftUI

struct EditSnippetView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @Environment(\.dismiss) private var dismiss

    private let snippetToEdit: SSHSnippet?

    @State private var name: String
    @State private var command: String
    @State private var runImmediately: Bool
    @State private var folderID: UUID?
    @State private var isQuickAction: Bool

    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case name
        case command
    }

    /// - Parameter folderID: For a new snippet, the folder it starts in.
    init(snippetToEdit: SSHSnippet? = nil, folderID: UUID? = nil) {
        self.snippetToEdit = snippetToEdit
        _name = State(initialValue: snippetToEdit?.name ?? "")
        _command = State(initialValue: snippetToEdit?.command ?? "")
        _runImmediately = State(initialValue: snippetToEdit?.runImmediately ?? true)
        _folderID = State(initialValue: snippetToEdit?.folderID ?? folderID)
        _isQuickAction = State(initialValue: snippetToEdit?.isQuickAction ?? false)
    }

    private var isEditing: Bool {
        snippetToEdit != nil
    }

    private var trimmedCommand: String {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section("Label") {
                TextField("e.g. Disk usage", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .command }
            }

            Section {
                TextField("e.g. df -h", text: $command, axis: .vertical)
                    .lineLimit(1...8)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .focused($focusedField, equals: .command)

                Toggle("Run Immediately", isOn: $runImmediately)
            } header: {
                Text("Command")
            } footer: {
                Text(runImmediately
                     ? "Tapping the snippet types the command and presses Return."
                     : "Tapping the snippet types the command without pressing Return, so you can edit it first.")
            }

            Section {
                Toggle(isOn: $isQuickAction) {
                    Label("Quick Action", systemImage: "bolt")
                }
            } footer: {
                Text(runImmediately
                     ? "Quick actions show in the Terminal tab, under your machines. Tapping one runs it and shows what it printed."
                     : "Quick actions show in the Terminal tab, under your machines. With Run Immediately off, tapping one opens the terminal and types it.")
            }

            if !snippetsStore.folders.isEmpty {
                Section {
                    Picker("Folder", selection: $folderID) {
                        Text("None").tag(UUID?.none)
                        ForEach(snippetsStore.folders) { folder in
                            Text(folderLabel(folder)).tag(UUID?.some(folder.id))
                        }
                    }
                } footer: {
                    Text(folderFooter)
                }
            }
        }
        .navigationTitle(isEditing ? "Edit Snippet" : "New Snippet")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .disabled(trimmedCommand.isEmpty)
            }
        }
        .onAppear {
            if !isEditing {
                focusedField = .name
            }
        }
    }

    /// e.g. "🐧 Bazzite · Bazzite only", so it's clear where the snippet will show.
    private func folderLabel(_ folder: SnippetFolder) -> String {
        guard folder.machineID != nil else { return folder.displayName }
        return "\(folder.displayName) · \(machinesStore.snippetScopeName(folder.machineID)) only"
    }

    private var folderFooter: String {
        guard let folder = snippetsStore.folder(withID: folderID) else {
            return "Snippets outside a folder show in every machine's terminal."
        }
        guard folder.machineID != nil else {
            return "This folder shows in every machine's terminal."
        }
        return "This folder shows only in \(machinesStore.snippetScopeName(folder.machineID))'s terminal."
    }

    private func save() {
        let snippet = SSHSnippet(
            id: snippetToEdit?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            // Keep interior newlines for multi-line snippets; trim only the ends.
            command: trimmedCommand,
            runImmediately: runImmediately,
            folderID: folderID,
            isQuickAction: isQuickAction
        )

        if isEditing {
            snippetsStore.update(snippet)
        } else {
            snippetsStore.add(snippet)
        }

        dismiss()
    }
}

#Preview {
    NavigationStack {
        EditSnippetView()
            .environmentObject(SSHSnippetsStore())
            .environmentObject(MachinesStore())
    }
}
