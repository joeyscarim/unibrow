import Foundation

/// Names for copies that would otherwise land on something already there.
nonisolated enum FileNames {
    /// "photo 2.jpg" for "photo.jpg", the way Finder numbers a copy. A
    /// folder's name has no extension: "Photos.2024" becomes "Photos.2024 2".
    static func numbered(_ name: String, _ number: Int, isFolder: Bool) -> String {
        let base = isFolder ? name : (name as NSString).deletingPathExtension
        let ext = isFolder ? "" : (name as NSString).pathExtension
        return ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
    }

    /// `name` if it's free, or else the first numbered name that is.
    static func available(
        for name: String,
        isFolder: Bool,
        isTaken: (String) async throws -> Bool
    ) async rethrows -> String {
        guard try await isTaken(name) else { return name }
        for number in 2...999 {
            let candidate = numbered(name, number, isFolder: isFolder)
            if try await !isTaken(candidate) {
                return candidate
            }
        }
        return numbered(name, Int.random(in: 1_000...999_999), isFolder: isFolder)
    }
}
