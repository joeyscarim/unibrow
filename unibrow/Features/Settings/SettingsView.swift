import SwiftUI

struct SettingsView: View {
    var body: some View {
        List {
            Section("Features") {
                NavigationLink {
                    FilesSettingsView()
                } label: {
                    Label("Files", systemImage: "folder")
                }

                NavigationLink {
                    TerminalSettingsView()
                } label: {
                    Label("Terminal", systemImage: "apple.terminal")
                }
            }

            Section("General") {
                AppearanceSettingsRow()

                NavigationLink {
                    BackupSettingsView()
                } label: {
                    Label("Backups", systemImage: "externaldrive.badge.timemachine")
                }
            }

            Section("About") {
                NavigationLink {
                    RoadmapView()
                } label: {
                    Label("Roadmap", systemImage: "map")
                }

                NavigationLink {
                    SecurityView()
                } label: {
                    Label("Security", systemImage: "lock.shield")
                }

                NavigationLink {
                    OpenSourcePackagesView()
                } label: {
                    Label("Open Source Packages", systemImage: "shippingbox")
                }

                LabeledContent {
                    Text(Self.appVersion)
                        .monospacedDigit()
                        .textSelection(.enabled)
                } label: {
                    Label("Version", systemImage: "info.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
    }

    /// e.g. "1.0 (1)": the marketing version and build number.
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
