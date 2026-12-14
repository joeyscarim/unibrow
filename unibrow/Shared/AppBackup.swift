import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Everything a backup file holds: machines, terminal snippets, favorite
/// folders, settings and the app icon.
///
/// Passwords are left out on purpose. The file is plain JSON that may end up in
/// iCloud Drive or be shared, so after a restore you enter passwords again
/// (unless this device's Keychain still has them). Trusted server keys are left
/// out too, so a backup file can't make the app trust a server.
///
/// Version 1 (before machines) had separate Files and Terminal connections
/// instead; those are still read and turned into machines on restore.
/// Favorites, settings and the icon were added to version 2 later; they're
/// optional, so older backups still read (and older apps skip them).
struct AppBackup: Codable {
    static let currentVersion = 2

    var version: Int
    var createdAt: Date
    var machines: [Machine]?
    /// Version 1 only.
    var smbConnections: [SavedConnection]?
    /// Version 1 only.
    var sshConnections: [SavedSSHConnection]?
    var snippetFolders: [SnippetFolder]
    var snippets: [SSHSnippet]
    var favoriteFolders: [FavoriteFolder]?
    /// UserDefaults values for the keys in `settingKeys`.
    var settings: [String: BackupSettingValue]?
    /// `AppIconOption.key` of the icon in use.
    var appIcon: String?

    init(
        machines: [Machine],
        snippetFolders: [SnippetFolder],
        snippets: [SSHSnippet],
        favoriteFolders: [FavoriteFolder] = [],
        settings: [String: BackupSettingValue] = [:],
        appIcon: String? = nil,
        createdAt: Date = .now
    ) {
        version = Self.currentVersion
        self.createdAt = createdAt
        self.machines = machines
        self.snippetFolders = snippetFolders
        self.snippets = snippets
        self.favoriteFolders = favoriteFolders
        self.settings = settings
        self.appIcon = appIcon
    }

    // MARK: Settings

    /// The settings a backup carries. Only these are saved and restored; any
    /// other key in a backup file is ignored. Not included: which groups are
    /// expanded (screen state), and trusted server keys (see above).
    static let settingKeys: [String] = [
        // General
        AppTheme.storageKey,
        AppAppearance.storageKey,
        // Files
        FilesBrowsingSettingsView.showBreadcrumbsKey,
        SMBStore.hideHiddenFilesKey,
        FileSortOrder.storageKey,
        SMBDirectoryView.galleryModeKey,
        MachineListLayout.filesStorageKey,
        // Video Player
        VideoPlayerSettingsView.allowAirPlayKey,
        VideoPlayerSettingsView.autoplayNextKey,
        VideoRepeatMode.storageKey,
        SubtitleDefault.storageKey,
        // Terminal (StoredTerminalPreferences)
        MachineListLayout.terminalStorageKey,
        "terminal_font_family",
        "terminal_font_size",
        "terminal_cursor_shape",
        "terminal_cursor_blinks",
        "terminal_bell",
        "terminal_copy_on_select",
        "terminal_scrollback",
    ]

    /// The settings that have been changed from their defaults on this device.
    static func currentSettings(in defaults: UserDefaults = .standard) -> [String: BackupSettingValue] {
        var settings: [String: BackupSettingValue] = [:]
        for key in settingKeys {
            if let object = defaults.object(forKey: key), let value = BackupSettingValue(object) {
                settings[key] = value
            }
        }
        return settings
    }

    /// Writes this backup's settings, leaving any it doesn't have as they are.
    /// Returns how many were written.
    @discardableResult
    func applySettings(to defaults: UserDefaults = .standard) -> Int {
        guard let settings else { return 0 }
        var count = 0
        for key in Self.settingKeys {
            guard let value = settings[key] else { continue }
            defaults.set(value.object, forKey: key)
            count += 1
        }
        return count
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

/// One setting's value in a backup: what UserDefaults holds for it.
enum BackupSettingValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init?(_ object: Any) {
        if let number = object as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
        } else if let string = object as? String {
            self = .string(string)
        } else {
            return nil
        }
    }

    var object: Any {
        switch self {
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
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
