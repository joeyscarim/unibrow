import SwiftUI

/// Settings → Files: browsing options, the video player and the thumbnail cache.
struct FilesSettingsView: View {
    static let showBreadcrumbsKey = "files_show_breadcrumbs"

    @EnvironmentObject private var smbStore: SMBStore
    @AppStorage(Self.showBreadcrumbsKey) private var showBreadcrumbs = true

    @State private var showingClearThumbnailCacheConfirmation = false
    @State private var thumbnailCacheSize = "—"
    @State private var isClearingCache = false

    var body: some View {
        List {
            Section("Browsing") {
                Toggle(isOn: Binding(
                    get: { smbStore.hideHiddenFiles },
                    set: { smbStore.hideHiddenFiles = $0 }
                )) {
                    Label("Hide Hidden Files", systemImage: "eye.slash")
                }

                Toggle(isOn: $showBreadcrumbs) {
                    Label("Show Breadcrumbs", systemImage: "chevron.forward.2")
                }
            }

            Section {
                NavigationLink {
                    VideoPlayerSettingsView()
                } label: {
                    Label("Video Player", systemImage: "play.rectangle")
                }
            }

            Section("Storage") {
                HStack {
                    Label("Thumbnail Cache", systemImage: "internaldrive")
                    Spacer()
                    if isClearingCache {
                        ProgressView()
                    } else {
                        Text(thumbnailCacheSize)
                            .foregroundStyle(.secondary)
                    }
                }

                Button(role: .destructive) {
                    showingClearThumbnailCacheConfirmation = true
                } label: {
                    Label("Clear Thumbnail Cache", systemImage: "trash")
                }
                .disabled(isClearingCache)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshCacheSize()
        }
        .alert("Clear Thumbnail Cache?", isPresented: $showingClearThumbnailCacheConfirmation) {
            Button("Clear Cache", role: .destructive) {
                Task {
                    isClearingCache = true
                    await smbStore.clearThumbnailCache()
                    await refreshCacheSize()
                    isClearingCache = false
                }
            }

            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This removes cached image and video thumbnails. They will be regenerated as needed.")
        }
    }

    private func refreshCacheSize() async {
        thumbnailCacheSize = await smbStore.formattedThumbnailCacheSize()
    }
}
