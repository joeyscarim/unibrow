import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Everything a backup file holds: saved connections and terminal snippets.
///
/// Passwords are left out on purpose. The file is plain JSON that may end up in
/// iCloud Drive or be shared, so after a restore you enter passwords again
/// (unless this device's Keychain still has them).
struct AppBackup: Codable {
    static let currentVersion = 1

    var version: Int
    var createdAt: Date
    var smbConnections: [SavedConnection]
    var sshConnections: [SavedSSHConnection]
    var snippetFolders: [SnippetFolder]
    var snippets: [SSHSnippet]

    init(
        smbConnections: [SavedConnection],
        sshConnections: [SavedSSHConnection],
        snippetFolders: [SnippetFolder],
        snippets: [SSHSnippet],
        createdAt: Date = .now
    ) {
        version = Self.currentVersion
        self.createdAt = createdAt
        self.smbConnections = smbConnections.map { connection in
            var connection = connection
            connection.password = ""
            return connection
        }
        self.sshConnections = sshConnections
        self.snippetFolders = snippetFolders
        self.snippets = snippets
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> AppBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(AppBackup.self, from: data)
        guard backup.version <= currentVersion else { throw BackupError.newerVersion }
        return backup
    }

    /// e.g. "Unibrow Backup 2026-12-12"
    static func defaultFileName(on date: Date = .now) -> String {
        "Unibrow Backup \(date.formatted(.iso8601.year().month().day()))"
    }

    /// Reads a backup the user picked in Files, which may live in iCloud Drive
    /// and not be downloaded yet.
    static func read(from url: URL) throws -> AppBackup {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var result: Result<Data, Error> = .failure(BackupError.unreadable)
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            result = Result { try Data(contentsOf: readURL) }
        }
        if let coordinatorError { throw coordinatorError }
        return try decode(result.get())
    }
}

nonisolated enum BackupError: LocalizedError {
    case unreadable
    case newerVersion

    var errorDescription: String? {
        switch self {
        case .unreadable: "The backup file couldn't be read."
        case .newerVersion: "This backup was made by a newer version of Unibrow. Update the app to restore it."
        }
    }
}

/// Wraps backup JSON for SwiftUI's file exporter.
nonisolated struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BackupError.unreadable }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
