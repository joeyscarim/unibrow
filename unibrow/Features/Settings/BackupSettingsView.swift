import SwiftUI
import UniformTypeIdentifiers

/// Settings → Backups: save connections and snippets to a file in Files, and
/// restore them from one.
struct BackupSettingsView: View {
    @EnvironmentObject private var savedConnectionsStore: SavedConnectionsStore
    @EnvironmentObject private var sshConnectionsStore: SavedSSHConnectionsStore
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore

    @State private var exportDocument: BackupDocument?
    @State private var showingImporter = false
    @State private var message: BackupMessage?

    var body: some View {
        List {
            Section {
                Button {
                    export()
                } label: {
                    Label("Back Up to Files", systemImage: "square.and.arrow.up")
                }

                Button {
                    showingImporter = true
                } label: {
                    Label("Restore from Backup", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("Saves your connections and snippets to a file. Passwords aren't included, so you may need to enter them again after restoring.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Backups")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: Binding(
                get: { exportDocument != nil },
                set: { if !$0 { exportDocument = nil } }
            ),
            document: exportDocument,
            contentType: .json,
            defaultFilename: AppBackup.defaultFileName()
        ) { result in
            if case .failure(let error) = result {
                message = BackupMessage(title: "Backup Failed", text: error.localizedDescription)
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                restore(from: url)
            case .failure(let error):
                message = BackupMessage(title: "Restore Failed", text: error.localizedDescription)
            }
        }
        .alert(item: $message) { message in
            Alert(title: Text(message.title), message: Text(message.text))
        }
    }

    private func export() {
        let backup = AppBackup(
            smbConnections: savedConnectionsStore.connections,
            sshConnections: sshConnectionsStore.connections,
            snippetFolders: snippetsStore.folders,
            snippets: snippetsStore.snippets
        )
        do {
            exportDocument = BackupDocument(data: try backup.encoded())
        } catch {
            message = BackupMessage(title: "Backup Failed", text: error.localizedDescription)
        }
    }

    private func restore(from url: URL) {
        let backup: AppBackup
        do {
            backup = try AppBackup.read(from: url)
        } catch is DecodingError {
            message = BackupMessage(title: "Restore Failed", text: "That file isn't a Unibrow backup.")
            return
        } catch {
            message = BackupMessage(title: "Restore Failed", text: error.localizedDescription)
            return
        }

        let connections = savedConnectionsStore.restore(backup.smbConnections)
            + sshConnectionsStore.restore(backup.sshConnections)
        let snippets = snippetsStore.restore(snippets: backup.snippets, folders: backup.snippetFolders)

        let text: String
        if connections == 0 && snippets == 0 {
            text = "Everything in this backup is already here."
        } else {
            text = "Added \(Self.count(connections, "connection")) and \(Self.count(snippets, "snippet")). Anything already here was left as is."
        }
        message = BackupMessage(title: "Backup Restored", text: text)
    }

    private static func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }
}

private struct BackupMessage: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}
