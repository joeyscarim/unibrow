import Foundation

/// The settings half of a backup. It lives with the iPhone app because the
/// keys belong to its screens; the Mac app reads the rest of a backup and
/// skips these.
extension AppBackup {
    /// The settings a backup carries. Only these are saved and restored; any
    /// other key in a backup file is ignored. Not included: which groups are
    /// expanded (screen state), and trusted server keys (see `AppBackup`).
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
}
