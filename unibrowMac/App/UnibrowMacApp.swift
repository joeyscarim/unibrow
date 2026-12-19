import AppKit
import SwiftUI

/// Unibrow for the Mac: browse the same machines as the iPhone app over SMB
/// and SFTP, and move files to and from them.
@main
struct UnibrowMacApp: App {
    static let transfersWindow = "transfers"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppModel.shared

    var body: some Scene {
        WindowGroup {
            BrowserWindow()
                .stores(app)
        }
        .defaultSize(width: 1040, height: 660)
        .commands {
            BrowserCommands()
        }

        Window("Transfers", id: Self.transfersWindow) {
            TransfersWindow()
                .stores(app)
        }
        .defaultSize(width: 540, height: 420)
        .keyboardShortcut("l", modifiers: [.command, .option])

        Settings {
            SettingsView()
                .stores(app)
        }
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
            .environmentObject(app.queue)
            .environmentObject(app.editing)
            .environmentObject(app.dockIcon)
    }
}

/// The menu bar items that act on the window in front.
struct BrowserCommands: Commands {
    @FocusedObject private var browser: BrowserModel?

    var body: some Commands {
        // The standard panel, with the release stage after the version.
        CommandGroup(replacing: .appInfo) {
            Button("About Unibrow") {
                NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: AppVersion.display])
            }
        }

        CommandGroup(after: .newItem) {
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
    }

    #if DEBUG
    /// Files the app was launched with, which only the window check uses.
    func application(_ application: NSApplication, open urls: [URL]) {
        DemoMode.handedFiles.append(contentsOf: urls.filter(\.isFileURL))
    }
    #endif

    /// Transfers carry on with every window closed, so the app stays open.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let app = AppModel.shared
        let transfers = app.queue.activeCount
        let editing = app.editing.sessions.count
        guard transfers > 0 || editing > 0 else { return .terminateNow }

        var reasons: [String] = []
        if transfers > 0 {
            reasons.append(transfers == 1
                ? "A transfer is still going. Quitting stops it; what's already copied stays."
                : "\(transfers) transfers are still going. Quitting stops them; what's already copied stays.")
        }
        if editing > 0 {
            reasons.append(editing == 1
                ? "A file is open in another app. A save made there after quitting won't be uploaded."
                : "\(editing) files are open in other apps. Saves made there after quitting won't be uploaded.")
        }
        let alert = NSAlert()
        alert.messageText = "Quit Unibrow?"
        alert.informativeText = reasons.joined(separator: "\n\n")
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        guard transfers > 0 else { return .terminateNow }

        // Give each transfer a moment to delete its unfinished file, so
        // nothing half-written is left on a server.
        app.queue.cancelAll()
        Task {
            let deadline = ContinuousClock.now + .seconds(8)
            while app.queue.activeCount > 0, ContinuousClock.now < deadline {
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
