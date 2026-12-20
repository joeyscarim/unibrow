import SwiftTerm
import SwiftUI

/// Opening the app's terminal and quick action windows.
@MainActor
enum TerminalWindows {
    static let terminal = "terminal"
    static let quickAction = "quick-action"

    /// Opens a terminal window on the machine: a new one each time.
    static func open(_ machine: Machine, with openWindow: OpenWindowAction) {
        openWindow(id: terminal, value: TerminalRequest(machineID: machine.id))
    }

    /// Opens a terminal on the machine and goes to `folder` in it.
    static func open(_ machine: Machine, in folder: String, with openWindow: OpenWindowAction) {
        openWindow(id: terminal, value: request(for: machine, in: folder))
    }

    /// Runs a quick action on a machine, in a window that shows what it
    /// prints. One that's only typed opens a terminal and types it there, to
    /// be finished by hand.
    static func run(_ snippet: SSHSnippet, on machine: Machine, with openWindow: OpenWindowAction) {
        switch window(toRun: snippet, on: machine) {
        case .output(let request): openWindow(id: quickAction, value: request)
        case .terminal(let request): openWindow(id: terminal, value: request)
        }
    }

    /// What running a quick action opens.
    enum RunWindow {
        /// A window of its own, which shows what it prints.
        case output(QuickActionRequest)
        /// For one that's only typed: a terminal that starts by typing it.
        case terminal(TerminalRequest)
    }

    /// A terminal on the machine that starts by going to `folder`.
    static func request(for machine: Machine, in folder: String) -> TerminalRequest {
        let request = TerminalRequest(machineID: machine.id)
        AppModel.shared.leave(.typing(Array(changeFolder(to: folder).utf8)), for: request.token)
        return request
    }

    static func window(toRun snippet: SSHSnippet, on machine: Machine) -> RunWindow {
        guard snippet.runImmediately else {
            let request = TerminalRequest(machineID: machine.id)
            AppModel.shared.leave(.typing(snippet.terminalBytes), for: request.token)
            return .terminal(request)
        }
        return .output(QuickActionRequest(snippetID: snippet.id, machineID: machine.id))
    }

    /// The line that takes a shell to a folder. It's quoted so that nothing
    /// in a folder's name is read as anything but its name.
    nonisolated static func changeFolder(to folder: String) -> String {
        "cd \(DirectTransferScripts.quote(folder))\r"
    }
}

/// A terminal window: a shell on one machine.
struct TerminalWindow: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var snippets: SSHSnippetsStore
    @Environment(\.openSettings) private var openSettings
    @StateObject private var model: TerminalModel
    @AppStorage(AppTheme.terminalStorageKey) private var chosenTheme = AppTheme.default.rawValue
    @AppStorage(MacTerminalOptions.optionIsMetaKey) private var optionIsMeta = false
    @AppStorage(SettingsView.tabKey) private var settingsTab = SettingsView.Tab.general
    @State private var newSnippet: SnippetDraft?
    private var preferences = StoredTerminalPreferences()

    init(request: TerminalRequest) {
        _model = StateObject(wrappedValue: TerminalModel(request: request))
    }

    private var theme: AppTheme {
        AppTheme.terminal(for: model.machine, chosen: chosenTheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            terminal
            if model.hasConnected, case .ended(let message) = model.phase {
                EndedBar(message: message, theme: theme) { model.connect() }
            }
        }
        .frame(minWidth: 420, minHeight: 240)
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        .toolbar { toolbar }
        .focusedSceneObject(model)
        .background(WindowReader { model.window = $0 })
        .onAppear { model.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            // Not `onDisappear`, which also runs when the window is only out of sight.
            if let closing = notification.object as? NSWindow, closing === model.window { model.shutDown() }
        }
        .hostKeyTrustAlert(challenge: model.hostKeyChallenge) { model.resolveHostKey(trusted: $0) }
        .sheet(item: $model.passwordPrompt) { prompt in
            PasswordSheet(machine: prompt.machine, kind: .ssh, message: prompt.message) { password, remember in
                model.submitPassword(password, remember: remember, for: prompt)
            }
        }
        .sheet(item: $newSnippet) { draft in
            SnippetEditor(draft: draft)
        }
    }

    private var terminal: some View {
        ZStack {
            theme.terminalBackground
            if let session = model.session {
                TerminalSurface(
                    end: session,
                    theme: theme,
                    preferences: preferences.value,
                    optionIsMeta: optionIsMeta,
                    onMake: { model.view = $0 },
                    onTitle: { model.setRemoteTitle($0) }
                )
                // Breathing room around the text; the color behind fills it.
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            cover
        }
    }

    /// What stands in front of the terminal while there's no shell to show.
    @ViewBuilder private var cover: some View {
        switch model.phase {
        case .connected:
            EmptyView()
        case .connecting:
            ProgressView("Connecting to \(model.title)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.terminalBackground)
                .environment(\.colorScheme, theme.terminalColorScheme)
        case .needsPassword:
            ContentUnavailableView {
                Label("Password Needed", systemImage: "key")
            } description: {
                Text("Enter the password for \(model.title) to connect.")
            } actions: {
                Button("Enter Password…") { model.askForPassword() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.terminalBackground)
            .environment(\.colorScheme, theme.terminalColorScheme)
        case .ended(let message):
            // Once a shell has been open, what it printed stays in view and
            // the bar under it says what happened.
            if !model.hasConnected {
                ContentUnavailableView {
                    Label("Couldn't Connect", systemImage: "exclamationmark.triangle")
                } description: {
                    ErrorMessageText(message ?? "The connection to \(model.title) closed.")
                } actions: {
                    Button("Try Again") { model.connect() }
                    Button("Enter Password…") { model.askForPassword() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.terminalBackground)
                .environment(\.colorScheme, theme.terminalColorScheme)
            }
        case .unavailable(let message):
            ContentUnavailableView {
                Label("No Terminal Here", systemImage: "apple.terminal")
            } description: {
                Text(message)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.terminalBackground)
            .environment(\.colorScheme, theme.terminalColorScheme)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu {
                SnippetMenuItems(store: snippets, machineID: model.request.machineID) { model.type($0) }
                    .disabled(!model.canType)
                Divider()
                Button("New Snippet…") { newSnippet = SnippetDraft() }
                Button("Edit Snippets…") {
                    settingsTab = .snippets
                    openSettings()
                }
            } label: {
                Label("Snippets", systemImage: "curlybraces")
            }
            .help("Type a saved command")
        }
        ToolbarItem {
            if model.phase == .connected {
                Button { model.disconnect() } label: { Label("Disconnect", systemImage: "bolt.horizontal.circle") }
                    .help("Close the connection")
            } else {
                Button { model.connect() } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    .disabled(!model.canReconnect)
                    .help("Connect again")
            }
        }
    }
}

/// Under a terminal whose shell has ended: what happened, and a way back in.
private struct EndedBar: View {
    let message: String?
    let theme: AppTheme
    let reconnect: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: message == nil ? "bolt.horizontal.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(message == nil ? Color.secondary : Color.orange)
            Text(summary)
                .lineLimit(2)
                .textSelection(.enabled)
                .help(message ?? "")
            Spacer(minLength: 12)
            Button("Reconnect", action: reconnect)
                .keyboardShortcut(.defaultAction)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.terminalBarBackground)
        .environment(\.colorScheme, theme.terminalColorScheme)
    }

    /// The first line of what went wrong; the rest is in the tooltip.
    private var summary: String {
        guard let message else { return "Disconnected." }
        return message.components(separatedBy: "\n").first ?? message
    }
}

/// The snippets one machine's terminal offers, as menu items: its folders,
/// each opening out to its snippets, then the snippets outside any folder.
struct SnippetMenuItems: View {
    @ObservedObject var store: SSHSnippetsStore
    let machineID: UUID
    let choose: (SSHSnippet) -> Void

    var body: some View {
        let folders = store.folders(onMachine: machineID)
        let loose = store.snippets(in: nil)
        if folders.isEmpty, loose.isEmpty {
            Text("No Snippets Yet")
        }
        ForEach(folders) { folder in
            Menu(folder.displayName) {
                let inside = store.snippets(in: folder.id)
                if inside.isEmpty {
                    Text("No Snippets in This Folder")
                }
                ForEach(inside) { snippet in
                    Button(snippet.menuTitle) { choose(snippet) }
                }
            }
        }
        if !folders.isEmpty, !loose.isEmpty {
            Divider()
        }
        ForEach(loose) { snippet in
            Button(snippet.menuTitle) { choose(snippet) }
        }
    }
}

extension SSHSnippet {
    /// Its name for a menu: one line, and not a long one. A snippet without
    /// a name goes by its command, which can be several lines.
    var menuTitle: String {
        let line = displayName.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 60 ? line.prefix(57) + "…" : line
    }
}
