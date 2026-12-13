import SwiftUI
import UniformTypeIdentifiers

/// Files → Files App: the folders picked from the Files app (iCloud Drive, On
/// My iPhone, or another app's storage). Add more with +, swipe to remove.
struct FilesAppFoldersView: View {
    @EnvironmentObject private var filesAppFolders: FilesAppFoldersStore
    @State private var showingFolderPicker = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if filesAppFolders.folders.isEmpty {
                ContentUnavailableView {
                    Label("No Folders", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("Add a folder from iCloud Drive, On My iPhone, or another app in Files.")
                } actions: {
                    Button("Add Folder") {
                        showingFolderPicker = true
                    }
                }
            } else {
                Section {
                    ForEach(filesAppFolders.folders) { folder in
                        NavigationLink(value: FilesPlace(machineID: FilesAppFolder.machineID, placeID: folder.placeID, stackOffset: 1)) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name)
                                    if let location = folder.location {
                                        Text(location)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: folder.location == nil ? "folder" : "icloud")
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                filesAppFolders.remove(folder)
                            } label: {
                                Label("Remove", systemImage: "minus.circle")
                            }
                        }
                    }
                } footer: {
                    Text("The app can only open folders you pick. Removing one here doesn't delete it.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(FilesAppRoute.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingFolderPicker = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Folder")
            }
        }
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
            do {
                try filesAppFolders.add(try result.get())
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .alert("Couldn't Add Folder", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
