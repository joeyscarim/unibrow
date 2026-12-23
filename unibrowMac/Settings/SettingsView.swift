import SwiftUI
import UniformTypeIdentifiers

/// The Mac app's settings: bringing machines over from the iPhone, the
/// terminal's look and its snippets, the menu bar, the app's icon, and the
/// SSH servers this Mac has been told to trust.
struct SettingsView: View {
    enum Tab: String {
        case general, terminal, snippets, menuBar, appIcon, trustedServers
    }

    /// The key the open tab is kept under, so a window can ask for one:
    /// a terminal's "Edit Snippets…" sets it and opens Settings.
    static let tabKey = "settings_tab"

    @AppStorage(SettingsView.tabKey) private var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            TerminalSettings()
                .tabItem { Label("Terminal", systemImage: "apple.terminal") }
                .tag(Tab.terminal)
            SnippetsSettings()
                .tabItem { Label("Snippets", systemImage: "curlybraces") }
                .tag(Tab.snippets)
            MenuBarSettings()
                .tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
                .tag(Tab.menuBar)
            AppIconSettings()
                .tabItem { Label("App Icon", systemImage: "app.badge") }
                .tag(Tab.appIcon)
            TrustedServersSettings()
                .tabItem { Label("Trusted Servers", systemImage: "checkmark.shield") }
                .tag(Tab.trustedServers)
        }
        .frame(width: 580, height: 460)
    }
}

private struct GeneralSettings: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("From your iPhone") {
                    BackupImportButton()
                }
            } header: {
                Text("Backup")
            } footer: {
                Text("In Unibrow on the iPhone, Settings → Backup makes a file. Importing it here adds the machines, favorites and snippets in it. Backups never hold passwords, so each machine asks for its password the first time.")
            }

            Section {
                LabeledContent("Downloads go to", value: "Your Downloads folder")
                LabeledContent("Deleting", value: "Asks first, and is for good")
            } header: {
                Text("Files")
            } footer: {
                Text("Download To… in the File menu puts a download somewhere else. A download never replaces a file: one with the same name gets a number. Servers have no Trash, so a delete can't be undone.")
            }
        }
        .formStyle(.grouped)
    }
}

/// The icon the app wears in the Dock.
struct AppIconSettings: View {
    @EnvironmentObject private var dockIcon: DockIconController

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ForEach(MacAppIcon.allCases) { icon in
                        choice(icon)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            } footer: {
                Text("The icon you choose is the one in the Dock. Keep Unibrow in the Dock and it stays there while the app is closed too. Finder and Spotlight always show Forest, the app's own icon.")
            }
        }
        .formStyle(.grouped)
    }

    private func choice(_ icon: MacAppIcon) -> some View {
        let isChosen = dockIcon.icon == icon
        return Button {
            dockIcon.icon = icon
        } label: {
            VStack(spacing: 4) {
                Image(nsImage: dockIcon.picture(of: icon))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 84, height: 84)
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(isChosen ? Color.accentColor.opacity(0.18) : .clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 2)
                    )
                Text(icon.name)
                    .font(.callout)
                    .foregroundStyle(isChosen ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The SSH server keys trusted so far. Forgetting one means the next
/// connection shows its key and asks again.
private struct TrustedServersSettings: View {
    @State private var hosts: [SSHKnownHost] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hosts.isEmpty {
                ContentUnavailableView(
                    "No Trusted Servers Yet",
                    systemImage: "checkmark.shield",
                    description: Text("The first time you connect to a machine over SSH, Unibrow shows its key and asks whether to trust it.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(hosts) { host in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.address)
                            Text("\(host.keyTypeName)  \(host.fingerprint)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button("Forget") {
                            SSHKnownHostsStore.forget(host: host.host, port: host.port)
                            hosts = SSHKnownHostsStore.all()
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("If a server's key changes, Unibrow warns you before connecting, and transfers refuse it until you've looked.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        }
        .onAppear { hosts = SSHKnownHostsStore.all() }
    }
}

/// Picks a backup file made on the iPhone and adds what's in it.
struct BackupImportButton: View {
    @EnvironmentObject private var app: AppModel
    @State private var isChoosing = false
    @State private var outcome: Outcome?

    private struct Outcome: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var body: some View {
        Button("Import a Backup…") { isChoosing = true }
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    switch app.importBackup(from: url) {
                    case .success(let summary):
                        outcome = Outcome(title: "Backup Imported", message: summary)
                    case .failure(let error):
                        outcome = Outcome(title: "That Backup Couldn't Be Read", message: FileErrorMessage.describe(error))
                    }
                case .failure(let error):
                    outcome = Outcome(title: "That Backup Couldn't Be Read", message: error.localizedDescription)
                }
            }
            .alert(
                outcome?.title ?? "",
                isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } }),
                presenting: outcome
            ) { _ in
                Button("OK") {}
            } message: { outcome in
                Text(outcome.message)
            }
    }
}
