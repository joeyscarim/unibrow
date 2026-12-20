//
//  unibrowApp.swift
//  unibrow
//

import SwiftUI

@main
struct unibrowApp: App {
    @StateObject private var smbStore = SMBStore()
    @StateObject private var machinesStore: MachinesStore
    /// Siri and Shortcuts suggest quick actions by name, so they hear of every change.
    @StateObject private var sshSnippetsStore = SSHSnippetsStore(didSave: UnibrowShortcuts.refreshQuickActionNames)
    /// Folders starred in Files.
    @StateObject private var favoriteFoldersStore = FavoriteFoldersStore()
    /// Folders picked from the Files app, browsed in Files.
    @StateObject private var filesAppFoldersStore = FilesAppFoldersStore()
    /// One SSH connection per machine, shared by Terminal, Files, Send To and quick actions.
    @StateObject private var sshPool = SSHConnectionPool()
    /// Which machines' services answer, shown in Files, Terminal and Machines.
    @StateObject private var machineStatus = MachineStatusStore()
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.default.rawValue
    @AppStorage(AppAppearance.storageKey) private var appearanceID = AppAppearance.system.rawValue

    private var theme: AppTheme { AppTheme(rawValue: themeID) ?? .default }
    private var appearance: AppAppearance { AppAppearance(rawValue: appearanceID) ?? .system }

    init() {
        let machines = MachinesStore()
        // Once: turn the old separate Files and Terminal connections into machines.
        machines.migrateLegacyConnectionsIfNeeded()
        _machinesStore = StateObject(wrappedValue: machines)
        // Files downloaded for Quick Look are deleted when it closes; these
        // are any left behind if the app quit while one was open.
        FilePreview.removeAll()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(smbStore)
                .environmentObject(machinesStore)
                .environmentObject(sshSnippetsStore)
                .environmentObject(favoriteFoldersStore)
                .environmentObject(filesAppFoldersStore)
                .environmentObject(sshPool)
                .environmentObject(machineStatus)
                .environment(\.appTheme, theme)
                .tint(theme.accent)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
