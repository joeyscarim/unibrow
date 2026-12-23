import AppKit
import SwiftUI

/// Unibrow for the Mac: browse the same machines as the iPhone app over SMB
/// and SFTP, and move files to and from them.
@main
struct UnibrowMacApp: App {
    static let browserWindow = "browser"
    static let transfersWindow = "transfers"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppModel.shared
    /// Read here as a setting, not by watching `AppPresence`: a scene
    /// watching an object crashes SwiftUI (macOS 26/27) when a window opens.
    @AppStorage(AppPresence.showInKey) private var showIn = AppPresence.ShowIn.dock

    var body: some Scene {
        WindowGroup(id: Self.browserWindow) {
            BrowserWindow()
                .stores(app)
        }
        .defaultSize(width: 1040, height: 660)
        .commands {
            BrowserCommands()
            TerminalCommands()
        }

        Window("Transfers", id: Self.transfersWindow) {
            TransfersWindow()
                .stores(app)
        }
        .defaultSize(width: 540, height: 420)
        .keyboardShortcut("l", modifiers: [.command, .option])

        // Tabs are browser windows too, opened with something to show: a
        // place, a folder, or a terminal. They're opened from File → New Tab,
        // the sidebar or the Terminal menu, so they have no "New Window" of
        // their own. A terminal is a connection, which isn't there to come
        // back to after a quit, so tabs aren't opened again at the next launch.
        WindowGroup(id: BrowserTabs.windowID, for: BrowserTab.self) { tab in
            BrowserWindow(tab: tab.wrappedValue)
                .stores(app)
        }
        .defaultSize(width: 1040, height: 660)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // Quick actions are run on a machine, from the Terminal menu or the
        // sidebar, and each is a connection: the same as terminals.
        WindowGroup(id: TerminalWindows.quickAction, for: QuickActionRequest.self) { request in
            if let request = request.wrappedValue {
                QuickActionWindow(request: request)
                    .stores(app)
            }
        }
        .defaultSize(width: 680, height: 420)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView()
                .stores(app)
        }

        // Taking the icon out of the menu bar (⌘-dragging it away) is the
        // same as choosing the Dock only in Settings.
        MenuBarExtra(isInserted: Binding(
            get: { showIn != .dock },
            set: { if !$0 { app.presence.showIn = .dock } }
        )) {
            MenuBarMenu()
                .stores(app)
        } label: {
            // Browski's silhouette, a template image so the menu bar colours
            // it (made by scripts/menu-bar-icon.swift).
            Image("MenuBarIcon")
                .accessibilityLabel("Unibrow")
        }
        .menuBarExtraStyle(.menu)
    }
}

extension View {
    /// Hands every window the things they all share.
    func stores(_ app: AppModel) -> some View {
        environmentObject(app)
            .environmentObject(app.machines)
            .environmentObject(app.status)
            .environmentObject(app.pool)
            .environmentObject(app.favorites)
            .environmentObject(app.snippets)
            .environmentObject(app.queue)
            .environmentObject(app.editing)
            .environmentObject(app.dockIcon)
            .environmentObject(app.menuBarItems)
            .environmentObject(app.menuBar)
            .environmentObject(app.presence)
    }
}

/// The menu bar items that act on the window in front.
struct BrowserCommands: Commands {
    @FocusedObject private var window: BrowserModel?
    @Environment(\.openWindow) private var openWindow

    /// The window in front while it shows files, unless its Copy To sheet is
    /// up: what's behind a sheet is out of reach until the sheet has gone.
    /// In a terminal tab, or while the pane under the files has the
    /// keyboard, these are all off, so keys like ⌘⌫ and ⌘D never act on
    /// files when the typing is going to a shell.
    private var browser: BrowserModel? {
        window?.copyRequest == nil && window?.keyboardTerminal == nil ? window : nil
    }

    /// On while the window in front shows its folder that way; choosing it
    /// switches the window to it.
    private func viewStyle(_ style: FileViewStyle) -> Binding<Bool> {
        Binding(
            get: { browser?.viewStyle == style },
            set: { if $0 { browser?.viewStyle = style } }
        )
    }

    var body: some Commands {
        // The standard panel, with the release stage after the version.
        CommandGroup(replacing: .appInfo) {
            Button("About Unibrow") {
                NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: AppVersion.display])
            }
        }

        CommandGroup(after: .newItem) {
            // Like Finder: the new tab shows what this one does.
            Button("New Tab") { BrowserTabs.duplicate(window, with: openWindow) }
                .keyboardShortcut("t")

            Divider()

            Button("New Folder…") { browser?.isNamingNewFolder = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browser?.isBrowsing != true)

            Divider()

            Button("Open") {
                if let browser, browser.selection.count == 1 { browser.open(browser.selection[0]) }
            }
            .keyboardShortcut("o")
            .disabled(browser?.selection.count != 1)

            Button("Quick Look") { browser?.quickLook() }
                .keyboardShortcut("y")
                .disabled(browser?.selection.contains { !$0.isDirectory } != true)

            Divider()

            Button("Upload…") { browser?.chooseFilesToUpload() }
                .keyboardShortcut("u")
                .disabled(browser?.isBrowsing != true)

            Button("Download") { browser?.downloadSelection() }
                .keyboardShortcut("d")
                .disabled(browser?.selection.isEmpty != false)

            Button("Download To…") { browser?.chooseFolderAndDownload() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(browser?.selection.isEmpty != false)

            Button("Copy To…") { browser?.chooseWhereToCopy() }
                .disabled(browser?.selection.isEmpty != false)

            Divider()

            Button("Rename") {
                if let browser, browser.selection.count == 1 { browser.renamingPath = browser.selection[0].path }
            }
            .disabled(browser?.selection.count != 1)

            Button("Delete…") { browser?.deleteFromMenu() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(browser?.selection.isEmpty != false)

            Button("Copy Path") { browser?.copyPaths() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(browser?.location == nil)
        }

        CommandGroup(after: .sidebar) {
            Toggle("as Icons", isOn: viewStyle(.icons))
                .keyboardShortcut("1")
                .disabled(browser == nil)
            Toggle("as List", isOn: viewStyle(.list))
                .keyboardShortcut("2")
                .disabled(browser == nil)

            Divider()

            // The list sorts by its column headers too; icons have none.
            Picker("Sort By", selection: Binding(
                get: { browser?.sort.key ?? .name },
                set: { key in
                    // Like Finder: newest and biggest first, names and kinds A to Z.
                    browser?.sort = FileSort(key: key, ascending: key == .name || key == .kind)
                }
            )) {
                Text("Name").tag(FileSort.Key.name)
                Text("Kind").tag(FileSort.Key.kind)
                Text("Date Modified").tag(FileSort.Key.modified)
                Text("Size").tag(FileSort.Key.size)
            }
            .disabled(browser == nil)

            Divider()

            Toggle("Show Hidden Files", isOn: Binding(
                get: { browser?.showsHiddenFiles ?? false },
                set: { browser?.showsHiddenFiles = $0 }
            ))
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(browser == nil)

            Button("Reload") { browser?.reload() }
                .keyboardShortcut("r")
                .disabled(browser?.location == nil)

            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { browser?.goBack() }
                .keyboardShortcut("[")
                .disabled(browser?.canGoBack != true)
            Button("Forward") { browser?.goForward() }
                .keyboardShortcut("]")
                .disabled(browser?.canGoForward != true)
            Button("Enclosing Folder") { browser?.goUpFromMenu() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(browser?.canGoUp != true)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DemoMode.startIfAsked()
        #endif
        AppModel.shared.startStatusChecks()
        AppModel.shared.dockIcon.start()
        AppModel.shared.presence.start()
        AppModel.shared.menuBar.start()
    }

    #if DEBUG
    /// Files the app was launched with, which only the window check uses.
    func application(_ application: NSApplication, open urls: [URL]) {
        DemoMode.take(urls.filter(\.isFileURL))
    }
    #endif

    /// Transfers carry on with every window closed, so the app stays open.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let app = AppModel.shared
        // A copy that a machine is doing by itself doesn't need this Mac,
        // once the machine has it under way.
        let unfinished = app.queue.jobs.filter { !$0.state.isOver }
        let direct = unfinished.count { $0.carriesOnAlone }
        let transfers = unfinished.count - direct
        let editing = app.editing.sessions.count
        let terminals = app.busyTerminalCount
        guard transfers > 0 || direct > 0 || editing > 0 || terminals > 0 else { return .terminateNow }

        var reasons: [String] = []
        if transfers > 0 {
            reasons.append(transfers == 1
                ? "A transfer is still going. Quitting stops it; what's already copied stays."
                : "\(transfers) transfers are still going. Quitting stops them; what's already copied stays.")
        }
        if direct > 0 {
            reasons.append(direct == 1
                ? "A copy that a machine is sending by itself carries on without Unibrow, but it won't be in the Transfers list afterwards to say how it ended."
                : "\(direct) copies that machines are sending by themselves carry on without Unibrow, but they won't be in the Transfers list afterwards to say how they ended.")
        }
        if editing > 0 {
            reasons.append(editing == 1
                ? "A file is open in another app. A save made there after quitting won't be uploaded."
                : "\(editing) files are open in other apps. Saves made there after quitting won't be uploaded.")
        }
        if terminals > 0 {
            reasons.append(terminals == 1
                ? "A terminal or quick action is still connected. Quitting closes it, and stops whatever is running in it."
                : "\(terminals) terminals and quick actions are still connected. Quitting closes them, and stops whatever is running in them.")
        }
        let alert = NSAlert()
        alert.messageText = "Quit Unibrow?"
        alert.informativeText = reasons.joined(separator: "\n\n")
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        guard transfers > 0 else { return .terminateNow }

        // Give each transfer a moment to delete its unfinished file, so
        // nothing half-written is left on a server. The ones the machines
        // are doing themselves are left to it.
        let stopping = unfinished.filter { !$0.carriesOnAlone }
        for job in stopping { job.cancel() }
        Task {
            let deadline = ContinuousClock.now + .seconds(8)
            while stopping.contains(where: { !$0.state.isOver }), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        TemporaryFiles.removeAll()
    }
}
