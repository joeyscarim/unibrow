import SwiftUI

/// Settings → Terminal.
struct TerminalSettingsView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore

    var body: some View {
        List {
            Section {
                NavigationLink {
                    SnippetsSettingsView()
                } label: {
                    LabeledContent {
                        Text("\(snippetsStore.snippets.count)")
                            .monospacedDigit()
                    } label: {
                        Label("Snippets", systemImage: "curlybraces")
                    }
                }
            } footer: {
                Text("Commands you run with one tap from the snippets panel in a terminal.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        TerminalSettingsView()
            .environmentObject(SSHSnippetsStore())
            .environmentObject(MachinesStore())
    }
}
