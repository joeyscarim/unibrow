import AppKit
import SwiftUI

/// A snippet on its way into the editor: a new one, or one to change.
struct SnippetDraft: Identifiable {
    let id = UUID()
    var editing: SSHSnippet?
    /// For a new snippet, the folder it starts in.
    var folderID: UUID?
}

/// A snippet folder on its way into the editor: a new one, or one to change.
struct SnippetFolderDraft: Identifiable {
    let id = UUID()
    var editing: SnippetFolder?
}

/// Makes or changes a snippet: its label, its command, whether choosing it
/// presses Return, whether it's a quick action, and its folder.
struct SnippetEditor: View {
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    private let editing: SSHSnippet?

    @State private var name: String
    @State private var command: String
    @State private var runImmediately: Bool
    @State private var isQuickAction: Bool
    @State private var folderID: UUID?

    init(draft: SnippetDraft) {
        editing = draft.editing
        _name = State(initialValue: draft.editing?.name ?? "")
        _command = State(initialValue: draft.editing?.command ?? "")
        _runImmediately = State(initialValue: draft.editing?.runImmediately ?? true)
        _isQuickAction = State(initialValue: draft.editing?.isQuickAction ?? false)
        _folderID = State(initialValue: draft.editing?.folderID ?? draft.folderID)
    }

    private var trimmedCommand: String {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Label", text: $name, prompt: Text("Disk usage"))
                    // Under its name rather than beside it: a command wants the width.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Command")
                        TextEditor(text: $command)
                            .font(.body.monospaced())
                            .multilineTextAlignment(.leading)
                            .autocorrectionDisabled()
                            .frame(minHeight: 84)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                            .accessibilityLabel("Command")
                    }
                } footer: {
                    Text("Commands are kept as plain text, here and in backups, so don't put a password in one.")
                }

                Section {
                    Toggle("Run Immediately", isOn: $runImmediately)
                } footer: {
                    Text(runImmediately
                         ? "Choosing the snippet types the command and presses Return."
                         : "Choosing the snippet types the command without pressing Return, so you can change it first.")
                }

                Section {
                    Toggle("Quick Action", isOn: $isQuickAction)
                } footer: {
                    Text(runImmediately
                         ? "Quick actions are in the Terminal menu and each machine's menu in the sidebar. Choosing one runs it and shows what it printed."
                         : "Quick actions are in the Terminal menu and each machine's menu in the sidebar. With Run Immediately off, choosing one opens a terminal and types it.")
                }

                if !snippets.folders.isEmpty {
                    Section {
                        Picker("Folder", selection: $folderID) {
                            Text("None").tag(UUID?.none)
                            ForEach(snippets.folders) { folder in
                                Text(folderLabel(folder)).tag(UUID?.some(folder.id))
                            }
                        }
                    } footer: {
                        Text(folderFooter)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedCommand.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 480, height: 600)
    }

    /// e.g. "🐧 Bazzite · Bazzite only", so it's clear where the snippet will show.
    private func folderLabel(_ folder: SnippetFolder) -> String {
        guard folder.machineID != nil else { return folder.displayName }
        return "\(folder.displayName) · \(app.snippetScopeName(folder.machineID)) only"
    }

    private var folderFooter: String {
        guard let folder = snippets.folder(withID: folderID) else {
            return "Snippets outside a folder show in every machine's terminal."
        }
        guard folder.machineID != nil else {
            return "This folder shows in every machine's terminal."
        }
        return "This folder shows only in \(app.snippetScopeName(folder.machineID))'s terminal."
    }

    private func save() {
        let snippet = SSHSnippet(
            id: editing?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            // Keep the line breaks inside a snippet of several lines; trim only the ends.
            command: trimmedCommand,
            runImmediately: runImmediately,
            folderID: folderID,
            isQuickAction: isQuickAction
        )
        if editing == nil {
            snippets.add(snippet)
        } else {
            snippets.update(snippet)
        }
        dismiss()
    }
}

/// Makes or changes a snippet folder: its name, an emoji to stand in for the
/// folder icon, and which machine's terminal it shows in.
struct SnippetFolderEditor: View {
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    private let editing: SnippetFolder?

    @State private var name: String
    @State private var emoji: String
    @State private var machineID: UUID?
    @FocusState private var emojiIsFocused: Bool

    private static let suggestions = ["🐧", "🍎", "🪟", "🎮", "🐳", "🔧", "📦", "🖥️", "🌐", "🔒", "📊", "⭐️"]

    init(draft: SnippetFolderDraft) {
        editing = draft.editing
        _name = State(initialValue: draft.editing?.name ?? "")
        _emoji = State(initialValue: draft.editing?.emoji ?? "")
        _machineID = State(initialValue: draft.editing?.machineID)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Bazzite"))
                }

                Section {
                    LabeledContent("Icon") {
                        HStack(spacing: 8) {
                            TextField("Emoji", text: $emoji, prompt: Text("📁"))
                                .labelsHidden()
                                .frame(width: 44)
                                .multilineTextAlignment(.center)
                                .focused($emojiIsFocused)
                                .onChange(of: emoji) { _, typed in
                                    // One emoji: the last one typed or picked.
                                    let kept = typed.last(where: \.isEmoji).map(String.init) ?? ""
                                    if kept != typed { emoji = kept }
                                }
                            Button("Choose…") {
                                emojiIsFocused = true
                                // After the field has the keyboard, so the picker types into it.
                                DispatchQueue.main.async { NSApp.orderFrontCharacterPalette(nil) }
                            }
                            if !emoji.isEmpty {
                                Button("Use Folder Icon") { emoji = "" }
                            }
                        }
                    }
                    HStack(spacing: 2) {
                        ForEach(Self.suggestions, id: \.self) { suggestion in
                            Button {
                                emoji = suggestion
                            } label: {
                                Text(suggestion)
                                    .font(.title3)
                                    .frame(width: 30, height: 30)
                                    .background(
                                        suggestion == emoji ? Color.accentColor.opacity(0.2) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Use \(suggestion)")
                        }
                    }
                } footer: {
                    Text("An emoji shows in place of the folder icon.")
                }

                Section {
                    Picker("Show On", selection: $machineID) {
                        Text("All Machines").tag(UUID?.none)
                        ForEach(app.listedMachines.filter { $0.appearsInTerminal || $0.id == machineID }) { machine in
                            Text(machine.name).tag(UUID?.some(machine.id))
                        }
                        if let machineID, app.machine(withID: machineID) == nil {
                            Text("Deleted Machine").tag(UUID?.some(machineID))
                        }
                    }
                } footer: {
                    Text(machineID == nil
                         ? "The folder and its snippets show in every machine's terminal."
                         : "The folder and its snippets show only in this machine's terminal.")
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 480, height: 420)
    }

    private func save() {
        let chosen = emoji.isEmpty ? nil : emoji
        if var folder = editing {
            folder.name = trimmedName
            folder.emoji = chosen
            folder.machineID = machineID
            snippets.updateFolder(folder)
        } else {
            snippets.addFolder(named: trimmedName, emoji: chosen, machineID: machineID)
        }
        dismiss()
    }
}

extension AppModel {
    /// "All Machines", the machine's name, or "Deleted Machine".
    func snippetScopeName(_ machineID: UUID?) -> String {
        guard let machineID else { return "All Machines" }
        return machine(withID: machineID)?.name ?? "Deleted Machine"
    }
}

private extension Character {
    /// True for characters drawn as emoji, but not plain digits or symbols
    /// like "#" that are technically emoji too.
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation
            || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}
