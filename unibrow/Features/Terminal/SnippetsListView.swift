import SwiftUI

/// Full list of snippets: tap to run (when a session is attached), swipe to edit/delete, drag to reorder.
struct SnippetsListView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @Environment(\.dismiss) private var dismiss

    /// Called when a snippet is tapped. Nil when there's no live session to send to.
    var onRun: ((SSHSnippet) -> Void)?

    @State private var snippetToEdit: SSHSnippet?
    @State private var isAddingSnippet = false

    var body: some View {
        List {
            if snippetsStore.snippets.isEmpty {
                ContentUnavailableView(
                    "No Snippets",
                    systemImage: "text.badge.star",
                    description: Text("Tap + to save a command you run often.")
                )
            } else {
                ForEach(snippetsStore.snippets) { snippet in
                    Button {
                        onRun?(snippet)
                        dismiss()
                    } label: {
                        SnippetRow(snippet: snippet)
                    }
                    .disabled(onRun == nil)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            snippetsStore.delete(snippet)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            snippetToEdit = snippet
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                    }
                }
                .onMove { source, destination in
                    snippetsStore.move(from: source, to: destination)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Snippets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if !snippetsStore.snippets.isEmpty {
                    EditButton()
                }
                Button {
                    isAddingSnippet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $isAddingSnippet) {
            NavigationStack {
                EditSnippetView()
            }
        }
        .sheet(item: $snippetToEdit) { snippet in
            NavigationStack {
                EditSnippetView(snippetToEdit: snippet)
            }
        }
    }
}

private struct SnippetRow: View {
    let snippet: SSHSnippet

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(snippet.displayName)
                    .foregroundStyle(.primary)

                if !snippet.name.isEmpty {
                    Text(snippet.command)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            Image(systemName: snippet.runImmediately ? "return" : "text.cursor")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(snippet.runImmediately ? "Runs immediately" : "Types without running")
        }
        .contentShape(Rectangle())
    }
}

#Preview {
    NavigationStack {
        SnippetsListView(onRun: { _ in })
            .environmentObject(SSHSnippetsStore())
    }
}
