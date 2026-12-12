import SwiftUI
import UIKit

/// Creates or edits a snippet folder: its name, and optionally an emoji shown
/// instead of the folder icon.
struct EditSnippetFolderView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @Environment(\.dismiss) private var dismiss

    private let folderToEdit: SnippetFolder?

    @State private var name: String
    @State private var emoji: String?
    @State private var isPickingEmoji = false
    @FocusState private var isNameFocused: Bool

    private static let suggestions = ["🐧", "🍎", "🪟", "🎮", "🐳", "🔧", "📦", "🖥️", "🌐", "🔒", "📊", "⭐️"]

    init(folderToEdit: SnippetFolder? = nil) {
        self.folderToEdit = folderToEdit
        _name = State(initialValue: folderToEdit?.name ?? "")
        _emoji = State(initialValue: folderToEdit?.emoji)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("e.g. Bazzite", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($isNameFocused)
                    .submitLabel(.done)
            }

            Section {
                HStack(spacing: 16) {
                    iconTile

                    VStack(alignment: .leading, spacing: 8) {
                        Button(emoji == nil ? "Choose Emoji" : "Change Emoji") {
                            isNameFocused = false
                            isPickingEmoji = true
                        }

                        if emoji != nil {
                            Button("Use Folder Icon") {
                                emoji = nil
                                isPickingEmoji = false
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.suggestions, id: \.self) { suggestion in
                            Button {
                                emoji = suggestion
                                isPickingEmoji = false
                            } label: {
                                Text(suggestion)
                                    .font(.title2)
                                    .frame(width: 40, height: 40)
                                    .background(
                                        suggestion == emoji ? Color.accentColor.opacity(0.2) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Use \(suggestion)")
                        }
                    }
                }
            } header: {
                Text("Icon")
            } footer: {
                Text("Tap the icon to pick any emoji, or use one of these.")
            }
        }
        .navigationTitle(folderToEdit == nil ? "New Folder" : "Edit Folder")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(trimmedName.isEmpty)
            }
        }
        .onAppear {
            if folderToEdit == nil { isNameFocused = true }
        }
    }

    /// The folder's icon as it will look in the snippets panel. Tapping it
    /// opens the emoji keyboard.
    private var iconTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.tertiarySystemFill))

            if emoji == nil {
                Image(systemName: "folder.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                    .allowsHitTesting(false)
            }

            EmojiInputField(emoji: $emoji, isActive: $isPickingEmoji)
        }
        .frame(width: 64, height: 64)
        .accessibilityElement()
        .accessibilityLabel(emoji.map { "Icon: \($0)" } ?? "Icon: folder")
        .accessibilityHint("Opens the emoji keyboard")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { isPickingEmoji = true }
    }

    private func save() {
        if var folder = folderToEdit {
            folder.name = trimmedName
            folder.emoji = emoji
            snippetsStore.updateFolder(folder)
        } else {
            snippetsStore.addFolder(named: trimmedName, emoji: emoji)
        }
        dismiss()
    }
}

/// A one-emoji text field that opens the emoji keyboard. It keeps only the
/// last emoji typed and closes the keyboard once one is picked.
private struct EmojiInputField: UIViewRepresentable {
    @Binding var emoji: String?
    @Binding var isActive: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> EmojiKeyboardTextField {
        let field = EmojiKeyboardTextField()
        field.font = .systemFont(ofSize: 38)
        field.textAlignment = .center
        field.tintColor = .clear
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: EmojiKeyboardTextField, context: Context) {
        context.coordinator.parent = self
        if field.text != (emoji ?? "") {
            field.text = emoji
        }
        if isActive, !field.isFirstResponder {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        } else if !isActive, field.isFirstResponder {
            DispatchQueue.main.async { field.resignFirstResponder() }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: EmojiInputField

        init(_ parent: EmojiInputField) {
            self.parent = parent
        }

        @objc func textChanged(_ field: UITextField) {
            guard let picked = (field.text ?? "").last(where: \.isEmoji) else {
                field.text = parent.emoji
                return
            }
            let emoji = String(picked)
            field.text = emoji
            parent.emoji = emoji
            parent.isActive = false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if !parent.isActive { parent.isActive = true }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isActive { parent.isActive = false }
        }
    }
}

/// Asks iOS for the emoji keyboard. Falls back to the usual keyboard if the
/// emoji one isn't turned on in Settings → General → Keyboard.
private final class EmojiKeyboardTextField: UITextField {
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
    }

    override var textInputContextIdentifier: String? { "" }

    override func caretRect(for position: UITextPosition) -> CGRect { .zero }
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
