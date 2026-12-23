import AppKit
import SwiftUI

/// What Unibrow's icon in the menu bar opens: your commands and quick
/// actions, then the app's windows, Settings and Quit.
struct MenuBarMenu: View {
    static let quitTitle = "Quit Unibrow"

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var items: MenuBarItemsStore
    @EnvironmentObject private var menuBar: MenuBarModel
    @EnvironmentObject private var presence: AppPresence
    /// Watched so a quick action's name, or its leaving, shows at once.
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general

    /// Whether a menu that's opening is this one: it has no menu above it,
    /// as the menus in the menu bar along the top of the screen do, and ends
    /// with Quit. (Right-click menus have no menu above them either.)
    static func isOurs(_ menu: NSMenu) -> Bool {
        menu.supermenu == nil && menu !== NSApp.mainMenu && menu.items.contains { $0.title == quitTitle }
    }

    var body: some View {
        if items.items.isEmpty {
            Button("Add a Command…") { openMenuBarSettings() }
        }
        // A quick action that's been deleted since is left out.
        ForEach(items.items.filter { !$0.isQuickAction || $0.quickAction != nil }) { item in
            row(item)
        }
        if let last = menuBar.lastRun {
            Divider()
            Text(lastRunText(last))
        }

        Divider()
        Button("Open Unibrow") { openBrowser() }
        Button(app.queue.activeCount > 0 ? "Transfers (\(app.queue.activeCount))" : "Transfers") {
            presence.showingWindow()
            openWindow(id: UnibrowMacApp.transfersWindow)
        }
        Divider()
        Button("Edit Menu Bar…") { openMenuBarSettings() }
        Button("Settings…") {
            presence.showingWindow()
            openSettings()
        }
        Divider()
        Button(Self.quitTitle) { NSApp.terminate(nil) }
    }

    @ViewBuilder private func row(_ item: MenuBarItem) -> some View {
        if menuBar.running.contains(item.id) {
            if menuBar.canStop(item) {
                Button("Stop “\(item.title)”") { menuBar.choose(item) }
            } else {
                Button("\(item.title) (Running…)") {}
                    .disabled(true)
            }
        } else if item.isToggle {
            Toggle(item.title, isOn: Binding(
                get: { menuBar.isOn[item.id] == true },
                set: { _ in menuBar.choose(item) }
            ))
        } else if let snippet = item.quickAction, !snippet.runImmediately, case .machine(let id) = item.place,
                  let machine = app.machine(withID: id) {
            // One that's only typed waits at a terminal's prompt, to be finished by hand.
            Button(item.title) {
                presence.showingWindow()
                TerminalWindows.run(snippet, on: machine, with: openWindow)
            }
        } else {
            Button(item.title) { menuBar.choose(item) }
        }
    }

    private func lastRunText(_ last: MenuBarModel.LastRun) -> String {
        let time = last.date.formatted(date: .omitted, time: .shortened)
        return last.succeeded ? "“\(last.title)” worked at \(time)" : "“\(last.title)” didn't work at \(time)"
    }

    /// Brings a browser window to the front, or opens one.
    private func openBrowser() {
        presence.showingWindow()
        if let window = app.browsers.allObjects.compactMap(\.window).first(where: { $0.isVisible || $0.isMiniaturized }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: UnibrowMacApp.browserWindow)
        }
    }

    private func openMenuBarSettings() {
        settingsTab = .menuBar
        presence.showingWindow()
        openSettings()
    }
}
