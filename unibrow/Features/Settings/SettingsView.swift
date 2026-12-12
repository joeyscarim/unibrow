import SwiftUI

struct SettingsView: View {
    @AppStorage(SubtitleDefault.storageKey) private var subtitleDefault = SubtitleDefault.automatic.rawValue

    var body: some View {
        List {
            Section("General") {
                AppearanceSettingsRow()

                NavigationLink {
                    FilesSettingsView()
                } label: {
                    Label("Files", systemImage: "folder")
                }
            }

            Section {
                Picker(selection: $subtitleDefault) {
                    ForEach(SubtitleDefault.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                } label: {
                    Label("Subtitles", systemImage: "captions.bubble")
                }
            } header: {
                Text("Video Player")
            } footer: {
                Text("Automatic shows the subtitles a video marks as default. You can still turn them on or off from the player.")
            }

            BackupSection()

            Section("About") {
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
