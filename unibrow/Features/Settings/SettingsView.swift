import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore
    @State private var knownHostCount = SSHKnownHostsStore.count
    private var terminalPreferences = StoredTerminalPreferences()

    var body: some View {
        List {
            Section {
                NavigationLink {
                    MachinesView()
                } label: {
                    LabeledContent {
                        Text("\(machinesStore.machines.count)")
                            .monospacedDigit()
                    } label: {
                        Label("Machines", systemImage: "externaldrive")
                    }
                }
            }

            Section("Files") {
                NavigationLink {
                    FavoritesSettingsView()
                } label: {
                    LabeledContent {
                        Text("\(favoritesStore.favorites.count)")
                            .monospacedDigit()
                    } label: {
                        Label("Favorites", systemImage: "star")
                    }
                }

                NavigationLink {
                    VideoPlayerSettingsView()
                } label: {
                    Label("Video Player", systemImage: "play.rectangle")
                }

                NavigationLink {
                    FilesBrowsingSettingsView()
                } label: {
                    Label("Browsing", systemImage: "folder")
                }
            }

            Section("Terminal") {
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

                NavigationLink {
                    TerminalAppearanceSettingsView()
                } label: {
                    LabeledContent {
                        Text("\(terminalPreferences.value.fontFamily.title) · \(terminalPreferences.value.fontSize) pt")
                    } label: {
                        Label("Appearance", systemImage: "textformat")
                    }
                }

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
            }

            Section("General") {
                ThemeSettingsRow()
                AppIconSettingsRow()

                NavigationLink {
                    BackupSettingsView()
                } label: {
                    Label("Backup Settings", systemImage: "externaldrive.badge.timemachine")
                }
            }

            Section("About") {
                NavigationLink {
                    MeetBrowskiView()
                } label: {
                    Label("Meet Browski", systemImage: "eye")
                }

                NavigationLink {
                    GuidesView()
                } label: {
                    Label("Guides", systemImage: "text.book.closed")
                }

                NavigationLink {
                    Guide.shortcuts.page
                } label: {
                    Label(Guide.shortcuts.title, systemImage: Guide.shortcuts.systemImage)
                }

                NavigationLink {
                    DocsView()
                } label: {
                    Label("Docs", systemImage: "book")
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
        .onAppear {
            knownHostCount = SSHKnownHostsStore.count
        }
    }

    /// The release stage shown after the version. The version itself has to be
    /// plain numbers, so the stage lives here. Empty once it's a full release.
    private static let releaseStage = "alpha"

    /// e.g. "0.3-alpha (1)": the marketing version, release stage and build number.
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        let stage = releaseStage.isEmpty ? "" : "-\(releaseStage)"
        return "\(version)\(stage) (\(build))"
    }
}

/// Settings → About → Docs: how the app works, and what's planned.
struct DocsView: View {
    var body: some View {
        List {
            Section {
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
                    PerformanceView()
                } label: {
                    Label("Performance", systemImage: "gauge.with.dots.needle.67percent")
                }

                NavigationLink {
                    ArchitectureView()
                } label: {
                    Label("Architecture", systemImage: "square.stack.3d.up")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Docs")
        .navigationBarTitleDisplayMode(.inline)
    }
}
