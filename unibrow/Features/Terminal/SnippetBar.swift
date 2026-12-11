import SwiftUI

/// Horizontal strip of snippet chips pinned above the keyboard. Tap to run; long-press to edit/delete.
struct SnippetBar: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore

    let isEnabled: Bool
    let onRun: (SSHSnippet) -> Void
    let onAdd: () -> Void
    let onEdit: (SSHSnippet) -> Void
    let onManage: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if snippetsStore.snippets.isEmpty {
                        Button(action: onAdd) {
                            Label("Add Snippet", systemImage: "plus")
                                .font(.footnote)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }

                    ForEach(snippetsStore.snippets) { snippet in
                        Button {
                            onRun(snippet)
                        } label: {
                            Text(snippet.displayName)
                                .font(.footnote.monospaced())
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .disabled(!isEnabled)
                        .contextMenu {
                            Button {
                                onRun(snippet)
                            } label: {
                                Label(snippet.runImmediately ? "Run" : "Type", systemImage: "play")
                            }
                            .disabled(!isEnabled)

                            Button {
                                onEdit(snippet)
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }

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
                }
                .padding(.horizontal, 12)
            }

            Button(action: onManage) {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .tint(.white)
            .accessibilityLabel("Manage Snippets")
            .padding(.trailing, 12)
        }
        .padding(.vertical, 6)
        .background(Color(white: 0.12))
    }
}
