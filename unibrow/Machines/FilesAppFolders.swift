import Combine
import Foundation

/// A folder picked from the Files app: in iCloud Drive, On My iPhone, or
/// another app's storage such as Dropbox. Files lists these under "Files App",
/// a row each.
///
/// iOS only lets the app into folders you pick, so each keeps a bookmark that
/// reopens it on later launches without asking again. Bookmarks only work on
/// this device, so folders aren't in backups.
struct FilesAppFolder: Identifiable, Codable, Hashable {
    /// Stands in for a machine ID, so favorites inside these folders are kept
    /// and listed like any machine's.
    static let machineID = UUID(uuidString: "F11E5A99-0000-4000-8000-000000000001")!
    nonisolated static let placeIDPrefix = "files-app-"

    let id: UUID
    /// The folder's name when it was picked, or what it was renamed to here.
    var name: String
    /// Where it lives, e.g. "iCloud Drive". nil when that can't be told.
    var location: String?
    var bookmark: Data

    init(id: UUID = UUID(), name: String, location: String?, bookmark: Data) {
        self.id = id
        self.name = name
        self.location = location
        self.bookmark = bookmark
    }

    /// Names the open place in Files, and its thumbnail cache.
    var placeID: String {
        Self.placeIDPrefix + id.uuidString
    }

    /// e.g. "iCloud Drive/Photos".
    var displayPath: String {
        location.map { "\($0)/\(name)" } ?? name
    }

    /// A cloud for iCloud Drive, a phone for the rest (On My iPhone, other apps).
    var systemImage: String {
        location == nil ? "iphone" : "icloud.fill"
    }

    nonisolated static func isFilesAppPlace(_ placeID: String) -> Bool {
        placeID.hasPrefix(placeIDPrefix)
    }
}

/// The folders picked from the Files app.
@MainActor
final class FilesAppFoldersStore: ObservableObject {
    static let storageKey = "files_app_folders"

    @Published private(set) var folders: [FilesAppFolder] = [] {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([FilesAppFolder].self, from: data) {
            folders = saved
        }
    }

    func folder(withPlaceID placeID: String) -> FilesAppFolder? {
        folders.first { $0.placeID == placeID }
    }

    /// Keeps a folder from the folder picker. Picking one that's already here
    /// returns that one.
    @discardableResult
    func add(_ url: URL) throws -> FilesAppFolder {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let path = url.standardizedFileURL.path
        if let existing = folders.first(where: { (try? resolvedURL(for: $0).standardizedFileURL.path) == path }) {
            return existing
        }

        let folder = FilesAppFolder(
            name: url.lastPathComponent,
            location: Self.location(of: url),
            bookmark: try url.bookmarkData()
        )
        folders.append(folder)
        return folder
    }

    /// Only the name shown here; the folder itself keeps its name.
    func rename(_ folder: FilesAppFolder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[index].name = trimmed
    }

    func remove(_ folder: FilesAppFolder) {
        folders.removeAll { $0.id == folder.id }
    }

    /// Where the folder is now. Follows it if it was moved or renamed, and
    /// refreshes a bookmark iOS says is out of date.
    func resolvedURL(for folder: FilesAppFolder) throws -> URL {
        var isStale = false
        let url = try URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &isStale)
        if isStale, let index = folders.firstIndex(where: { $0.id == folder.id }) {
            let accessing = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData() {
                folders[index].bookmark = fresh
            }
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    /// "iCloud Drive" for folders in it. Other places (On My iPhone, other
    /// apps) can't be told apart reliably from the path, so they get nil.
    private static func location(of url: URL) -> String? {
        url.path.contains("/Mobile Documents/com~apple~CloudDocs") ? "iCloud Drive" : nil
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
