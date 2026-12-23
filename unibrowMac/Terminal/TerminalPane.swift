import SwiftTerm
import SwiftUI

/// Opening terminals, which are tabs of a browser window, and quick action
/// windows.
@MainActor
enum TerminalWindows {
    static let quickAction = "quick-action"

    /// Opens a new shell on the machine, in a tab of its own.
    static func open(_ machine: Machine, with openWindow: OpenWindowAction) {
        open(TerminalRequest(machineID: machine.id), with: openWindow)
    }

    /// Opens a new shell on the machine that goes to `folder`, in a tab of its own.
    static func open(_ machine: Machine, in folder: String, with openWindow: OpenWindowAction) {
        open(request(for: machine, in: folder), with: openWindow)
    }

    /// Opens a tab that shows this terminal: next to the browser window in
    /// front, or as a window of its own when there's none.
    static func open(_ request: TerminalRequest, with openWindow: OpenWindowAction) {
        BrowserTabs.open(.terminal(request), with: openWindow)
    }

    /// Runs a quick action on a machine, in a window that shows what it
    /// prints. One that's only typed opens a terminal and types it there, to
    /// be finished by hand.
    static func run(_ snippet: SSHSnippet, on machine: Machine, with openWindow: OpenWindowAction) {
        switch window(toRun: snippet, on: machine) {
        case .output(let request): openWindow(id: quickAction, value: request)
        case .terminal(let request): open(request, with: openWindow)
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

/// A shell on one machine: the whole of a terminal tab, or the pane under a
/// tab's files. It ends when the tab closes.
struct TerminalPane: View {
    @ObservedObject var model: TerminalModel
    /// In the pane under the files: smaller, and it only takes the keyboard
    /// when asked to.
    var isPane = false
    var takesKeyboard = true
    @AppStorage(AppTheme.terminalStorageKey) private var chosenTheme = AppTheme.default.rawValue
    @AppStorage(MacTerminalOptions.optionIsMetaKey) private var optionIsMeta = false
    private var preferences = StoredTerminalPreferences()

    init(model: TerminalModel, isPane: Bool = false, takesKeyboard: Bool = true) {
        self.model = model
        self.isPane = isPane
        self.takesKeyboard = takesKeyboard
    }

    private var theme: AppTheme {
        AppTheme.terminal(for: model.machine, chosen: chosenTheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            terminal
            if model.hasConnected, case .ended(let message) = model.phase {
                // Return in a pane is the files' (opening what's selected).
                EndedBar(message: message, theme: theme, returnReconnects: !isPane) { model.connect() }
            }
        }
        .frame(minWidth: isPane ? 0 : 420, minHeight: isPane ? 60 : 240)
        .onAppear { model.start() }
        .hostKeyTrustAlert(challenge: model.hostKeyChallenge) { model.resolveHostKey(trusted: $0) }
        .sheet(item: $model.passwordPrompt) { prompt in
            PasswordSheet(machine: prompt.machine, kind: .ssh, message: prompt.message) { password, remember in
                model.submitPassword(password, remember: remember, for: prompt)
            }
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
                    // The same view each time the pane comes back, so what
                    // was on the screen and above it is still there.
                    reusing: model.view,
                    onMake: { model.view = $0 },
                    onTitle: { model.setRemoteTitle($0) },
                    takesKeyboard: takesKeyboard,
                    onFocus: { [weak model = self.model] in
                        if model?.hasKeyboard != $0 { model?.hasKeyboard = $0 }
                    }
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
}

/// Under a terminal whose shell has ended: what happened, and a way back in.
private struct EndedBar: View {
    let message: String?
    let theme: AppTheme
    var returnReconnects = true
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
            if returnReconnects {
                Button("Reconnect", action: reconnect)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Reconnect", action: reconnect)
            }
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
