import SwiftUI

/// Settings → Terminal.
struct TerminalSettingsView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @State private var knownHostCount = SSHKnownHostsStore.count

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

            Section {
                NavigationLink {
                    KnownHostsView()
                } label: {
                    LabeledContent {
                        Text("\(knownHostCount)")
                            .monospacedDigit()
                    } label: {
                        Label("Known Hosts", systemImage: "key")
                    }
                }
            } footer: {
                Text("The keys of machines you've trusted. SSH and SFTP check each machine against its key every time they connect.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            knownHostCount = SSHKnownHostsStore.count
        }
    }
}

#Preview {
    NavigationStack {
        TerminalSettingsView()
            .environmentObject(SSHSnippetsStore())
            .environmentObject(MachinesStore())
    }
}
