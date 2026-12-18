import SwiftUI
import UniformTypeIdentifiers

/// Settings → General → Backup Settings: save machines, snippets, favorite
/// folders, settings and the app icon to a file in Files, and restore them.
struct BackupSettingsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore

    @State private var exportDocument: BackupDocument?
    @State private var showingImporter = false
    @State private var message: BackupMessage?

    /// White title and green icon, like the other Settings rows. A Button in a
    /// List would otherwise color its whole label green.
    private func actionLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
                .foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: systemImage)
        }
    }

    var body: some View {
        List {
            Section {
                Button {
                    export()
                } label: {
                    actionLabel("Back Up to Files", systemImage: "square.and.arrow.up")
                }

                Button {
                    showingImporter = true
                } label: {
                    actionLabel("Restore from Backup", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("Saves your machines, snippets, favorites and settings to a file. Passwords and trusted server keys aren't included.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Backup Settings")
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
                Task { await restore(from: url) }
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
            machines: machinesStore.machinesForBackup,
            snippetFolders: snippetsStore.folders,
            snippets: snippetsStore.snippets,
            favoriteFolders: favoritesStore.favorites,
            settings: AppBackup.currentSettings(),
            appIcon: AppIconOption.current?.key
        )
        do {
            exportDocument = BackupDocument(data: try backup.encoded())
        } catch {
            message = BackupMessage(title: "Backup Failed", text: error.localizedDescription)
        }
    }

    private func restore(from url: URL) async {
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

        let machines = machinesStore.restore(backup.machines ?? [])
            + machinesStore.restoreLegacy(smb: backup.smbConnections ?? [], ssh: backup.sshConnections ?? [])
        let snippets = snippetsStore.restore(snippets: backup.snippets, folders: backup.snippetFolders)
        let favorites = favoritesStore.restore(backup.favoriteFolders ?? [])
        let settings = backup.applySettings()
        // Last, since iOS shows its own alert for an icon change.
        if let key = backup.appIcon, let icon = AppIconOption.all.first(where: { $0.key == key }) {
            _ = await icon.apply()
        }

        var lines: [String] = []
        if machines == 0 && snippets == 0 && favorites == 0 {
            lines.append(settings > 0
                ? "Your machines, snippets and favorites in this backup are already here."
                : "Everything in this backup is already here.")
        } else {
            lines.append("Added \(Self.list([Self.count(machines, "machine"), Self.count(snippets, "snippet"), Self.count(favorites, "favorite")])). Anything already here was left as is.")
        }
        if settings > 0 {
            lines.append("Settings were restored.")
        }
        message = BackupMessage(title: "Backup Restored", text: lines.joined(separator: " "))
    }

    /// "a, b and c"
    private static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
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
