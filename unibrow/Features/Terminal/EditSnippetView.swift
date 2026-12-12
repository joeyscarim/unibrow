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
    @State private var machineID: UUID?

    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case name
        case command
    }

    /// - Parameters:
    ///   - folderID: For a new snippet, the folder it starts in.
    ///   - machineID: For a new snippet, the machine it starts limited to (nil for all).
    init(snippetToEdit: SSHSnippet? = nil, folderID: UUID? = nil, machineID: UUID? = nil) {
        self.snippetToEdit = snippetToEdit
        _name = State(initialValue: snippetToEdit?.name ?? "")
        _command = State(initialValue: snippetToEdit?.command ?? "")
        _runImmediately = State(initialValue: snippetToEdit?.runImmediately ?? true)
        _folderID = State(initialValue: snippetToEdit?.folderID ?? folderID)
        _machineID = State(initialValue: snippetToEdit == nil ? machineID : snippetToEdit?.machineID)
    }

    /// Machines a snippet can be limited to: the ones that open in Terminal, plus
    /// the one it's already limited to if that machine no longer does.
    private var machineChoices: [Machine] {
        machinesStore.machines.filter { $0.appearsInTerminal || $0.id == machineID }
    }

    /// The snippet is limited to a machine that has since been deleted.
    private var machineIsMissing: Bool {
        guard let machineID else { return false }
        return machinesStore.machine(withID: machineID) == nil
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
                Picker("Show On", selection: $machineID) {
                    Text("All Machines").tag(UUID?.none)
                    ForEach(machineChoices) { machine in
                        Text(machine.name).tag(UUID?.some(machine.id))
                    }
                    if machineIsMissing {
                        Text("Deleted Machine").tag(machineID)
                    }
                }

                if !snippetsStore.folders.isEmpty {
                    Picker("Folder", selection: $folderID) {
                        Text("None").tag(UUID?.none)
                        ForEach(snippetsStore.folders) { folder in
                            Text(folder.displayName).tag(UUID?.some(folder.id))
                        }
                    }
                }
            } footer: {
                Text(machineID == nil
                     ? "Shows in the snippets panel of every machine's terminal."
                     : "Shows only in this machine's terminal.")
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

    private func save() {
        let snippet = SSHSnippet(
            id: snippetToEdit?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            // Keep interior newlines for multi-line snippets; trim only the ends.
            command: trimmedCommand,
            runImmediately: runImmediately,
            folderID: folderID,
            machineID: machineID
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
