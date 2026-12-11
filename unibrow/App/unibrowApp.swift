//
//  unibrowApp.swift
//  unibrow
//

import SwiftUI

@main
struct unibrowApp: App {
    
    @StateObject private var smbStore = SMBStore()
     @StateObject private var savedConnectionsStore = SavedConnectionsStore()
     @StateObject private var sshConnectionsStore = SavedSSHConnectionsStore()
     @StateObject private var sshSnippetsStore = SSHSnippetsStore()
     @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.default.rawValue
     @AppStorage(AppAppearance.storageKey) private var appearanceID = AppAppearance.system.rawValue

     private var theme: AppTheme { AppTheme(rawValue: themeID) ?? .default }
     private var appearance: AppAppearance { AppAppearance(rawValue: appearanceID) ?? .system }

     var body: some Scene {
         WindowGroup {
             ContentView()
                 .environmentObject(smbStore)
                 .environmentObject(savedConnectionsStore)
                 .environmentObject(sshConnectionsStore)
                 .environmentObject(sshSnippetsStore)
                 .environment(\.appTheme, theme)
                 .tint(theme.accent)
                 .preferredColorScheme(appearance.colorScheme)
         }
     }
    
   
}
