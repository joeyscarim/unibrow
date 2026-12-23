import SwiftTerm
import SwiftUI

/// The Terminal menu: opening terminals and running quick actions on
/// machines, and what acts on the terminal in the window in front.
struct TerminalCommands: Commands {
    @FocusedObject private var terminal: TerminalModel?
    @FocusedObject private var quickAction: QuickActionModel?
    @FocusedObject private var browser: BrowserModel?
    /// Watched so the lists of machines and snippets keep up.
    @ObservedObject private var machines = AppModel.shared.machines
    @ObservedObject private var snippets = AppModel.shared.snippets
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general
    @AppStorage(StoredTerminalPreferences.fontSizeKey) private var fontSize = TerminalPreferences.defaultFontSize

    private var app: AppModel { .shared }

    /// The machine of the window in front, when a terminal can be opened on it.
    private var frontMachine: Machine? {
        let machine = terminal?.machine ?? quickAction?.machine ?? browser?.machine
        return machine?.appearsInTerminal == true ? machine : nil
    }

    /// The terminal text in the window in front: a shell's, or a quick action's output.
    private var text: TerminalView? {
        terminal?.view ?? quickAction?.view
    }

    var body: some Commands {
        CommandMenu("Terminal") {
            Button(frontMachine.map { "New Terminal on \($0.name)" } ?? "New Terminal") {
                guard let frontMachine else { return }
                // In a new tab. From a browser window showing files, it starts
                // in the folder that's open.
                if terminal == nil || terminal === browser?.paneTerminal, quickAction == nil, let browser {
                    TerminalWindows.open(browser.newTerminalRequest(on: frontMachine.id), with: openWindow)
                } else {
                    TerminalWindows.open(frontMachine, with: openWindow)
                }
            }
            .keyboardShortcut("t", modifiers: [.command, .control])
            .disabled(frontMachine == nil)

            Menu("New Terminal On") {
                let choices = app.terminalMachines
                if choices.isEmpty {
                    Text("No Machines with SSH")
                }
                ForEach(choices) { machine in
                    Button(machine.name) { TerminalWindows.open(machine, with: openWindow) }
                }
            }

            // The pane under a tab's files, with a shell on their machine.
            Button(browser?.paneTerminal == nil ? "Show Terminal Pane" : "Hide Terminal Pane") { browser?.togglePane() }
                .keyboardShortcut("j")
                .disabled(browser.map { $0.paneTerminal != nil || $0.canShowPane } != true)
            Button("Move Terminal Pane to New Tab") { browser?.movePaneToNewTab() }
                .disabled(browser?.paneTerminal == nil)

            Divider()

            Menu("Snippets") {
                if let terminal {
                    SnippetMenuItems(store: snippets, machineID: terminal.request.machineID) { terminal.type($0) }
                }
            }
            .disabled(terminal?.canType != true)

            Menu("Quick Actions") {
                QuickActionMenuItems(store: snippets, machines: app.terminalMachines, machine: frontMachine) { snippet, machine in
                    TerminalWindows.run(snippet, on: machine, with: openWindow)
                }
            }

            Button("Edit Snippets…") {
                settingsTab = .snippets
                openSettings()
            }

            Divider()

            if terminal?.phase == .connected {
                Button("Disconnect") { terminal?.disconnect() }
            } else {
                Button("Reconnect") { terminal?.connect() }
                    .disabled(terminal?.canReconnect != true)
            }

            Button("Clear Scrollback") { terminal?.view?.clearScrollback() }
                .keyboardShortcut("k")
                .disabled(terminal?.view == nil)

            Divider()

            Button("Find…") { text?.find(.showFindInterface) }
                .keyboardShortcut("f")
                .disabled(text == nil)
            Button("Find Next") { text?.find(.nextMatch) }
                .keyboardShortcut("g")
                .disabled(text == nil)
            Button("Find Previous") { text?.find(.previousMatch) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(text == nil)

            Divider()

            // The size is one setting, so this changes it in every terminal.
            Button("Bigger Text") { fontSize = min(fontSize + 1, TerminalPreferences.fontSizeRange.upperBound) }
                .keyboardShortcut("+")
                .disabled(text == nil || fontSize >= TerminalPreferences.fontSizeRange.upperBound)
            Button("Smaller Text") { fontSize = max(fontSize - 1, TerminalPreferences.fontSizeRange.lowerBound) }
                .keyboardShortcut("-")
                .disabled(text == nil || fontSize <= TerminalPreferences.fontSizeRange.lowerBound)
            Button("Default Text Size") { fontSize = TerminalPreferences.defaultFontSize }
                .keyboardShortcut("0")
                .disabled(text == nil || fontSize == TerminalPreferences.defaultFontSize)
        }
    }
}
