import SwiftUI

/// Settings → Files → Browsing: what folders show.
struct FilesBrowsingSettingsView: View {
    static let showBreadcrumbsKey = "files_show_breadcrumbs"

    @EnvironmentObject private var smbStore: SMBStore
    @AppStorage(Self.showBreadcrumbsKey) private var showBreadcrumbs = true

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { smbStore.hideHiddenFiles },
                    set: { smbStore.hideHiddenFiles = $0 }
                )) {
                    Label("Hide Hidden Files", systemImage: "eye.slash")
                }

                Toggle(isOn: $showBreadcrumbs) {
                    Label("Show Breadcrumbs", systemImage: "chevron.forward.2")
                }
            } footer: {
                Text("Hidden files are ones whose names start with a dot, and ones the server marks hidden. Breadcrumbs are the path bar at the top of a folder; tap a folder in it to go back there.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Browsing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings → Files → Storage: the thumbnail cache.
struct FilesStorageSettingsView: View {
    @EnvironmentObject private var smbStore: SMBStore

    @State private var showingClearThumbnailCacheConfirmation = false
    @State private var thumbnailCacheSize = "—"
    @State private var isClearingCache = false

    var body: some View {
        List {
            Section {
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
            } footer: {
                Text("Thumbnails of photos and videos are kept on this iPhone so folders open quickly. Clearing them is safe; they're made again as needed.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Storage")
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
