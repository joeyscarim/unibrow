import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// Asks for a quick action to be run on a machine, in a window of its own.
/// Each has a number of its own, so the same one can be run twice.
struct QuickActionRequest: Codable, Hashable {
    var snippetID: UUID
    var machineID: UUID
    var token = UUID()
}

/// One quick action window: the command running on its machine, and what it
/// takes to get there (a password, a yes to the server's key).
@MainActor
final class QuickActionModel: ObservableObject {
    let request: QuickActionRequest

    @Published private(set) var run: QuickActionRun?
    @Published private(set) var snippet: SSHSnippet?
    @Published private(set) var machine: Machine?
    /// Why there's nothing to run, when there isn't.
    @Published private(set) var problem: String?
    /// Waiting for a password before it can run.
    @Published private(set) var needsPassword = false
    @Published var passwordPrompt: PasswordPrompt?

    weak var window: NSWindow?
    /// The view showing the output, for the window check.
    weak var view: TerminalView?

    private let app = AppModel.shared
    private var observations: Set<AnyCancellable> = []
    private var hasStarted = false

    init(request: QuickActionRequest) {
        self.request = request
    }

    var title: String {
        snippet?.menuTitle ?? "Quick Action"
    }

    /// Called when the window appears: runs the command.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        app.quickActions.add(self)
        guard let snippet = app.snippets.snippets.first(where: { $0.id == request.snippetID }) else {
            problem = "That snippet isn't there any more."
            return
        }
        self.snippet = snippet
        runAgain()
    }

    /// Runs the command: the first time, or again.
    func runAgain() {
        guard let snippet else { return }
        if let run {
            run.start()
            return
        }
        guard let machine = app.machine(withID: request.machineID) else {
            problem = PlaceError.noMachine.localizedDescription
            return
        }
        self.machine = machine
        guard let login = app.terminalLogin(for: machine) else {
            problem = app.demo != nil
                ? "The demo machines are folders on this Mac, so there's nothing to run a command on."
                : "\(machine.name) isn't set up for SSH any more."
            return
        }
        guard let signIn = login.signIn else {
            needsPassword = true
            if passwordPrompt == nil { passwordPrompt = PasswordPrompt(machine: machine, message: nil) }
            return
        }
        needsPassword = false

        let run = QuickActionRun(
            snippet: snippet,
            machineName: machine.name,
            connection: login.connection,
            pool: app.pool,
            authentication: signIn
        )
        self.run = run
        // Tells of the new value just before it's set.
        run.$state
            .sink { [weak self, weak run] state in
                guard let self, let run, case .failed = state, run.signInWasRefused, self.app.demo == nil else { return }
                self.passwordPrompt = PasswordPrompt(machine: machine, message: PasswordPrompt.refused)
            }
            .store(in: &observations)
        run.start()
    }

    func askForPassword() {
        guard let machine else { return }
        passwordPrompt = PasswordPrompt(machine: machine, message: nil)
    }

    func submitPassword(_ password: String, remember: Bool, for prompt: PasswordPrompt) {
        app.setPassword(password, for: prompt.machine, kind: .ssh, remember: remember)
        passwordPrompt = nil
        runAgain()
    }

    /// Opens a terminal on the machine, in a tab, and closes this window. The terminal
    /// carries on in the command's own shell when it can (the command and
    /// what it printed, then the prompt), and otherwise opens a new one.
    func openTerminal(with openWindow: OpenWindowAction) {
        guard let terminal = terminalRequest() else { return }
        TerminalWindows.open(terminal, with: openWindow)
        window?.close()
    }

    /// A terminal on the machine, left the command's shell to carry on in
    /// when there's one to leave.
    func terminalRequest() -> TerminalRequest? {
        guard let machine else { return nil }
        let terminal = TerminalRequest(machineID: machine.id)
        if let handoff = run?.handOff() {
            app.leave(.handoff(handoff), for: terminal.token)
        }
        return terminal
    }

    func copyOutput() {
        guard let run else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(run.output, forType: .string)
    }

    /// Called when the window closes: stops the command and hangs up.
    func shutDown() {
        observations.removeAll()
        run?.resolveHostKey(trusted: false)
        run?.close()
        passwordPrompt = nil
        app.quickActions.remove(self)
    }
}

/// The window a quick action runs in: what it prints, shown in a terminal
/// like the terminal windows' (colors, width, font), and how it ended.
/// Closing the window stops a command that's still running.
struct QuickActionWindow: View {
    @StateObject private var model: QuickActionModel
    @AppStorage(AppTheme.terminalStorageKey) private var chosenTheme = AppTheme.default.rawValue

    init(request: QuickActionRequest) {
        _model = StateObject(wrappedValue: QuickActionModel(request: request))
    }

    private var theme: AppTheme {
        AppTheme.terminal(for: model.machine, chosen: chosenTheme)
    }

    var body: some View {
        content
            .frame(minWidth: 420, minHeight: 200)
            .navigationTitle(model.title)
            .navigationSubtitle(model.machine?.name ?? "")
            .focusedSceneObject(model)
            .background(WindowReader { model.window = $0 })
            .onAppear { model.start() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
                if let closing = notification.object as? NSWindow, closing === model.window { model.shutDown() }
            }
            .sheet(item: $model.passwordPrompt) { prompt in
                PasswordSheet(machine: prompt.machine, kind: .ssh, message: prompt.message) { password, remember in
                    model.submitPassword(password, remember: remember, for: prompt)
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let run = model.run {
            QuickActionOutput(run: run, model: model, theme: theme)
        } else if let problem = model.problem {
            ContentUnavailableView {
                Label("Couldn't Run It", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            }
        } else if model.needsPassword {
            ContentUnavailableView {
                Label("Password Needed", systemImage: "key")
            } description: {
                Text("Enter the password for \(model.machine?.name ?? "the machine") to run this.")
            } actions: {
                Button("Enter Password…") { model.askForPassword() }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A quick action's output and how it's going.
private struct QuickActionOutput: View {
    @ObservedObject var run: QuickActionRun
    @ObservedObject var model: QuickActionModel
    let theme: AppTheme

    @Environment(\.openWindow) private var openWindow
    @State private var copied = false
    private var preferences = StoredTerminalPreferences()

    var body: some View {
        VStack(spacing: 0) {
            TerminalSurface(
                end: run,
                theme: theme,
                preferences: preferences.value,
                isReadOnly: true,
                onMake: { model.view = $0 }
            )
            // Breathing room around the text, as in the terminal.
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(theme.terminalBackground)
            .overlay(alignment: .topLeading) {
                if !run.hasOutput, !run.isRunning, !isFailure {
                    Text("No output.")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(theme.terminalForeground.opacity(0.6))
                        .padding(12)
                }
            }
            statusBar
        }
        .toolbar {
            ToolbarItem {
                Button {
                    model.copyOutput()
                    copied = true
                } label: {
                    Label("Copy Output", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(!run.hasOutput)
                .help("Copy what it printed")
            }
            ToolbarItem {
                if run.isRunning {
                    Button { run.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .help("Stop the command")
                } else {
                    Button {
                        copied = false
                        model.runAgain()
                    } label: {
                        Label("Run Again", systemImage: "arrow.clockwise")
                    }
                    .help("Run it again")
                }
            }
        }
        .hostKeyTrustAlert(challenge: run.pendingHostKey) { run.resolveHostKey(trusted: $0) }
    }

    private var isFailure: Bool {
        if case .failed = run.state { return true }
        return false
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            statusIcon
            Text(statusText)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 12)
            Button("Open in Terminal") { model.openTerminal(with: openWindow) }
                .help("Carry on in a terminal on \(run.machineName)")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.terminalBarBackground)
        .environment(\.colorScheme, theme.terminalColorScheme)
    }

    @ViewBuilder private var statusIcon: some View {
        switch run.state {
        case .connecting, .running:
            ProgressView()
                .controlSize(.small)
        case .finished(0):
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .finished(let exitCode) where exitCode == 126 || exitCode == 127:
            // The shell's codes for a command it couldn't run or couldn't find.
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .finished:
            // Many commands use a nonzero code as an answer, not a failure:
            // `grep` and `pgrep` exit with 1 when nothing matched.
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .stopped:
            Image(systemName: "stop.circle.fill")
                .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch run.state {
        case .connecting: "Connecting to \(run.machineName)…"
        case .running: "Running on \(run.machineName)…"
        case .finished(0): "Done"
        case .finished(127): "Command not found (code 127)"
        case .finished(126): "Command couldn't run (code 126)"
        case .finished(let exitCode): "Exited with code \(exitCode)"
        case .failed(let message): message.components(separatedBy: "\n").first ?? message
        case .stopped: "Stopped"
        }
    }
}

/// Quick actions as menu items.
///
/// With a machine, the ones that run on it: its own (in a folder for that
/// machine) and the ones for any machine. Without, every quick action: each
/// machine's own under its name, then the ones for any machine, each opening
/// out to the machines it could run on.
struct QuickActionMenuItems: View {
    @ObservedObject var store: SSHSnippetsStore
    /// The machines a terminal can be opened on.
    let machines: [Machine]
    var machine: Machine?
    let run: (SSHSnippet, Machine) -> Void

    var body: some View {
        let actions = store.quickActions
        let forAny = actions.filter { home(of: $0) == nil }
        if let machine {
            let own = actions.filter { home(of: $0)?.id == machine.id }
            if own.isEmpty, forAny.isEmpty {
                Text("No Quick Actions Yet")
            }
            ForEach(own) { snippet in
                Button(snippet.menuTitle) { run(snippet, machine) }
            }
            if !own.isEmpty, !forAny.isEmpty {
                Divider()
            }
            ForEach(forAny) { snippet in
                Button(snippet.menuTitle) { run(snippet, machine) }
            }
        } else {
            let owners = machines.filter { machine in actions.contains { home(of: $0)?.id == machine.id } }
            if owners.isEmpty, forAny.isEmpty {
                Text("No Quick Actions Yet")
            }
            ForEach(owners) { owner in
                Menu(owner.name) {
                    ForEach(actions.filter { home(of: $0)?.id == owner.id }) { snippet in
                        Button(snippet.menuTitle) { run(snippet, owner) }
                    }
                }
            }
            if !owners.isEmpty, !forAny.isEmpty {
                Divider()
            }
            ForEach(forAny) { snippet in
                if machines.count == 1, let only = machines.first {
                    Button(snippet.menuTitle) { run(snippet, only) }
                } else {
                    Menu(snippet.menuTitle) {
                        if machines.isEmpty {
                            Text("No Machines with SSH")
                        }
                        ForEach(machines) { machine in
                            Button(machine.name) { run(snippet, machine) }
                        }
                    }
                }
            }
        }
    }

    /// The machine a quick action always runs on: its folder's, when the
    /// folder is for one machine and a terminal can be opened on it.
    private func home(of snippet: SSHSnippet) -> Machine? {
        guard let id = store.folder(withID: snippet.folderID)?.machineID else { return nil }
        return machines.first { $0.id == id }
    }
}
