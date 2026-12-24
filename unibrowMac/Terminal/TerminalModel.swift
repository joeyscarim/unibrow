import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// Asks for a terminal on a machine. Each has a number of its own, so a
/// machine can have several, each in a tab.
struct TerminalRequest: Codable, Hashable {
    var machineID: UUID
    var token = UUID()
}

/// What a terminal can start with instead of an empty shell.
enum TerminalStart {
    /// A quick action's shell, to carry on in.
    case handoff(QuickActionHandoff)
    /// Something to type once the shell is at its prompt.
    case typing([UInt8])

    /// Lets go of it, when no window came to take it.
    func discard() {
        if case .handoff(let handoff) = self { handoff.discard() }
    }
}

/// Asks for a machine's SSH password, for a terminal or a quick action.
struct PasswordPrompt: Identifiable {
    let id = UUID()
    let machine: Machine
    /// Why it's being asked for again, if it is.
    let message: String?

    static let refused = "That username and password weren't accepted."
}

/// One terminal, which a browser tab is, or which shows in a pane under a
/// tab's files: the machine it's for, the shell open on it, and what it takes
/// to get there (a password, a yes to the server's key).
@MainActor
final class TerminalModel: ObservableObject {
    enum Phase: Equatable {
        case connecting
        case connected
        /// No password is saved, or the one tried was turned down.
        case needsPassword
        /// The shell ended: by itself (nil), or with what went wrong.
        case ended(String?)
        /// There's nothing to connect to.
        case unavailable(String)
    }

    let request: TerminalRequest

    @Published private(set) var phase = Phase.connecting
    @Published private(set) var machine: Machine?
    /// The shell. A new one replaces it if the machine's address or login
    /// has changed by the time it connects again.
    @Published private(set) var session: SSHSession?
    @Published private(set) var hostKeyChallenge: SSHHostKeyChallenge?
    @Published var passwordPrompt: PasswordPrompt?
    /// What a program on the machine has named the terminal, if one has.
    @Published private(set) var remoteTitle = ""
    /// Whether a shell has been open in this terminal, so there may be
    /// something on the screen worth keeping in view.
    @Published private(set) var hasConnected = false
    /// Whether its view has the keyboard, so the window's keys go to it and
    /// not to the files next to it.
    @Published var hasKeyboard = false

    /// The window (or tab) it's in.
    weak var window: NSWindow?
    /// The terminal view, for the menu commands that act on it. Kept while
    /// the window shows something else, so it comes back as it was.
    var view: TerminalView?

    private let app = AppModel.shared
    private var observations: Set<AnyCancellable> = []
    private var hasStarted = false
    /// Typed into the next shell once it's at its prompt.
    private var typeWhenReady: [[UInt8]] = []

    init(request: TerminalRequest) {
        self.request = request
    }

    var title: String {
        machine?.name ?? "Terminal"
    }

    /// What the machine calls the terminal, or else who's signed in where.
    var subtitle: String {
        if phase == .connected, !remoteTitle.isEmpty { return remoteTitle }
        guard let machine else { return "" }
        return machine.displayAddress(at: app.status.address(of: machine))
    }

    // MARK: - Connecting

    /// Called when it's first shown: opens the shell.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        app.terminals.add(self)

        let start = app.takeStart(for: request.token)
        if case .typing(let bytes) = start { typeWhenReady.append(bytes) }
        if case .handoff(let handoff) = start {
            guard let machine = app.machine(withID: request.machineID),
                  let login = app.terminalLogin(for: machine), let signIn = login.signIn else {
                handoff.discard()
                return connect()
            }
            self.machine = machine
            let session = SSHSession(connection: login.connection, pool: app.pool, authentication: signIn)
            watch(session)
            if session.adopt(handoff) { return }
            handoff.discard()
        }
        connect()
    }

    /// Opens a shell: the first, or another after one has ended.
    func connect() {
        guard let machine = app.machine(withID: request.machineID) else {
            return unavailable(PlaceError.noMachine.localizedDescription)
        }
        self.machine = machine
        guard let login = app.terminalLogin(for: machine) else {
            return unavailable(app.demo != nil
                ? "The demo machines are folders on this Mac, so there's no terminal to open on them."
                : "\(machine.name) isn't set up for SSH any more.")
        }
        guard let signIn = login.signIn else {
            phase = .needsPassword
            if passwordPrompt == nil { passwordPrompt = PasswordPrompt(machine: machine, message: nil) }
            return
        }

        if let session, session.connection == login.connection {
            session.connect()
        } else {
            session?.disconnect()
            let session = SSHSession(connection: login.connection, pool: app.pool, authentication: signIn)
            watch(session)
            session.connect()
        }
        for bytes in typeWhenReady { session?.sendWhenReady(bytes) }
        typeWhenReady.removeAll()
    }

    func disconnect() {
        session?.disconnect()
    }

    /// Called when its window closes, or its machine goes: hangs up.
    func shutDown() {
        observations.removeAll()
        session?.resolveHostKey(trusted: false)
        session?.disconnect()
        hostKeyChallenge = nil
        passwordPrompt = nil
        app.terminals.remove(self)
    }

    private func unavailable(_ message: String) {
        observations.removeAll()
        session?.disconnect()
        session = nil
        phase = .unavailable(message)
    }

    private func watch(_ session: SSHSession) {
        observations.removeAll()
        self.session = session
        // Both tell of the new value just before it's set.
        session.$state
            .sink { [weak self, weak session] state in
                guard let self, let session else { return }
                self.sessionChanged(to: state, of: session)
            }
            .store(in: &observations)
        session.$pendingHostKey
            .sink { [weak self] challenge in self?.hostKeyChallenge = challenge }
            .store(in: &observations)
    }

    private func sessionChanged(to state: SSHSession.State, of session: SSHSession) {
        switch state {
        case .idle, .connecting:
            phase = .connecting
        case .connected:
            hasConnected = true
            phase = .connected
        case .closed(let message):
            remoteTitle = ""
            // The check's server signs in with a key: there's no password to ask for.
            if session.signInWasRefused, app.demo == nil, let machine {
                phase = .needsPassword
                passwordPrompt = PasswordPrompt(machine: machine, message: PasswordPrompt.refused)
            } else {
                phase = .ended(message)
            }
        }
    }

    // MARK: - Passwords and server keys

    func askForPassword() {
        guard let machine else { return }
        passwordPrompt = PasswordPrompt(machine: machine, message: nil)
    }

    func submitPassword(_ password: String, remember: Bool, for prompt: PasswordPrompt) {
        app.setPassword(password, for: prompt.machine, kind: .ssh, remember: remember)
        passwordPrompt = nil
        connect()
    }

    func resolveHostKey(trusted: Bool) {
        session?.resolveHostKey(trusted: trusted)
    }

    // MARK: - What it does

    var canType: Bool {
        phase == .connected
    }

    /// Whether there's a shell to open again: none is open or on its way,
    /// and the machine is still there.
    var canReconnect: Bool {
        switch phase {
        case .connected, .connecting, .unavailable: false
        case .needsPassword, .ended: machine != nil
        }
    }

    /// Types a snippet at the prompt, and presses Return if it's one that runs.
    func type(_ snippet: SSHSnippet) {
        guard canType else { return }
        session?.send(snippet.terminalBytes)
        focus()
    }

    /// Gives the terminal the keyboard.
    func focus() {
        guard let view, let window = view.window else { return }
        window.makeFirstResponder(view)
    }

    /// A program named the window. The name is whatever the machine sent, so
    /// it's kept to one short line. Shells often send the same name at every
    /// prompt, which is skipped so the window doesn't redraw for nothing.
    func setRemoteTitle(_ title: String) {
        let line = title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let shortened = String(String(String.UnicodeScalarView(line)).prefix(120))
        if remoteTitle != shortened { remoteTitle = shortened }
    }

}
