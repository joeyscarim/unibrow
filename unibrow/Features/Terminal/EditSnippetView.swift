import SwiftUI

struct EditSnippetView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @Environment(\.dismiss) private var dismiss

    private let snippetToEdit: SSHSnippet?

    @State private var name: String
    @State private var command: String
    @State private var runImmediately: Bool

    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case name
        case command
    }

    init(snippetToEdit: SSHSnippet? = nil) {
        self.snippetToEdit = snippetToEdit
        _name = State(initialValue: snippetToEdit?.name ?? "")
        _command = State(initialValue: snippetToEdit?.command ?? "")
        _runImmediately = State(initialValue: snippetToEdit?.runImmediately ?? true)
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
            runImmediately: runImmediately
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
    }
}
