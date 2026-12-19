import Foundation

/// How Files orders a folder, in the list and the gallery alike. Folders
/// always come first. Set in Settings → Files → Browsing.
enum FileSortOrder: String, CaseIterable, Identifiable {
    case name
    case newestFirst
    case oldestFirst

    static let storageKey = "files_sort_order"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Name"
        case .newestFirst: "Newest First"
        case .oldestFirst: "Oldest First"
        }
    }

    /// By date modified for the date orders; files without a date go after
    /// those with one, and ties go by name.
    func sorted(_ items: [SMBItem]) -> [SMBItem] {
        items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            if self != .name {
                switch (lhs.modificationDate, rhs.modificationDate) {
                case let (l?, r?) where l != r:
                    return self == .newestFirst ? l > r : l < r
                case (.some, nil):
                    return true
                case (nil, .some):
                    return false
                default:
                    break
                }
            }
            // Like the Finder: ignores case, and IMG_9 comes before IMG_10.
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
