import AppKit
import Citadel
import Combine
import SwiftUI

/// Everything the Mac app's windows share: the saved machines, whether they
/// answer, the SSH connections, favorites, snippets, the transfer queue, the
/// files open in other apps, the chosen app icon, and the menu bar's items
/// and where the app shows itself.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let machines: MachinesStore
    let status = MachineStatusStore()
    let pool = SSHConnectionPool()
    let favorites = FavoriteFoldersStore()
    let snippets: SSHSnippetsStore
    let queue = TransferQueue()
    let editing: EditSessions
    let dockIcon = DockIconController()
    let menuBarItems: MenuBarItemsStore
    let menuBar: MenuBarModel
    let presence = AppPresence()

    /// Set in demo mode, to open places without a server.
    private(set) var demo: DemoContent?

    /// Where Copy To last put something, so its sheet opens there next time.
    var lastCopyDestination: BrowserModel.Location?

    /// The open browser windows.
    let browsers = NSHashTable<BrowserModel>.weakObjects()
    /// The open terminals, in browser windows and their tabs.
    let terminals = NSHashTable<TerminalModel>.weakObjects()
    /// The open quick action windows.
    let quickActions = NSHashTable<QuickActionModel>.weakObjects()
    /// Asks a browser window to open one of the app's other windows, which
    /// only a view can do. With several open, the first to hear it answers.
    let windowRequests = PassthroughSubject<WindowRequest, Never>()

    enum OtherWindow {
        case transfers, settings
        case terminal(TerminalRequest)
        case quickAction(QuickActionRequest)
        /// A tab next to the browser window in front, showing this.
        case tab(BrowserTab.Opening)
    }

    /// One ask for a window. Taken by the browser window that answers, so no
    /// other does: which windows are open can change while it's being heard,
    /// since a tab it opens is a browser window too.
    final class WindowRequest {
        let window: OtherWindow
        var isTaken = false

        init(_ window: OtherWindow) {
            self.window = window
        }
    }

    func requestWindow(_ window: OtherWindow) {
        windowRequests.send(WindowRequest(window))
    }

    /// What terminals on their way to opening start with, by the
    /// number on their request.
    private var terminalStarts: [UUID: TerminalStart] = [:]
    /// Shells on their way from one window to another (a pane taken out to
    /// a tab of its own), by the number on their request.
    private var movingTerminals: [UUID: TerminalModel] = [:]

    /// Passwords typed with "Remember" off: kept until the app quits.
    private var unsavedPasswords: [String: String] = [:]
    private var observations: Set<AnyCancellable> = []
    private var statusTimer: Timer?

    init() {
        machines = MachinesStore()
        editing = EditSessions(queue: queue)

        // Leftovers from a crash: copies made for Quick Look, an editor or a drag.
        TemporaryFiles.removeLeftovers()
        #if DEBUG
        if DemoMode.isAsked { demo = try? DemoContent() }
        #endif
        // The demo has snippets of its own, kept apart from the real ones.
        snippets = demo?.snippets ?? SSHSnippetsStore()
        // And menu bar items of its own.
        menuBarItems = demo?.menuBarItems ?? MenuBarItemsStore()
        menuBar = MenuBarModel(items: menuBarItems, defaults: demo?.menuBarDefaults ?? .standard)

        queue.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateDockBadge() }
            .store(in: &observations)
        machines.$machines
            .dropFirst()
            .sink { [weak self] _ in
                Task { await self?.refreshStatus() }
            }
            .store(in: &observations)
    }

    // MARK: Status

    /// Checks which machines answer now, and again every half minute while
    /// the app is in front.
    func startStatusChecks() {
        Task { await refreshStatus() }
        guard statusTimer == nil else { return }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSApp.isActive else { return }
                Task { await self.refreshStatus() }
            }
        }
    }

    func refreshStatus() async {
        guard demo == nil else { return }
        await status.refresh(machines.machines)
    }

    // MARK: Passwords

    /// The machine's password: the one typed this session, or the Keychain's.
    /// nil when nobody has given one yet, so it has to be asked for.
    func password(for machine: Machine, kind: MachinesStore.PasswordKind) -> String? {
        let account = MachinesStore.passwordAccount(for: machine.id, kind: kind)
        if let typed = unsavedPasswords[account] { return typed }
        let saved = machines.password(for: machine, kind: kind)
        return saved.isEmpty ? nil : saved
    }

    /// Keeps a password that was typed: in the Keychain, or with `remember`
    /// off only until the app quits. An empty one (a guest login) can't go in
    /// the Keychain, so it's kept until the app quits too.
    func setPassword(_ password: String, for machine: Machine, kind: MachinesStore.PasswordKind, remember: Bool) {
        let account = MachinesStore.passwordAccount(for: machine.id, kind: kind)
        if remember, !password.isEmpty {
            unsavedPasswords[account] = nil
            machines.setPassword(password, for: machine, kind: kind)
        } else {
            unsavedPasswords[account] = password
        }
    }

    /// Saves what the machine form has for a password. An empty one removes
    /// the saved password, so the next connection asks.
    func savePassword(_ password: String, for machine: Machine, kind: MachinesStore.PasswordKind) {
        unsavedPasswords[MachinesStore.passwordAccount(for: machine.id, kind: kind)] = nil
        machines.setPassword(password, for: machine, kind: kind)
    }

    /// The machines the sidebar lists.
    var listedMachines: [Machine] {
        demo?.machines ?? machines.machines
    }

    /// Whether a machine's service answered the last check. An SSH connection
    /// that's open right now counts as answering.
    func reachability(of machine: Machine, _ service: MachineStatusStore.Service) -> MachineStatusStore.Reachability? {
        if demo != nil { return .online }
        if service == .ssh, pool.isConnected(machine.id) { return .online }
        return status.status(of: machine, service)
    }

    // MARK: Terminals

    /// The machines a terminal can be opened on.
    var terminalMachines: [Machine] {
        listedMachines.filter(\.appearsInTerminal)
    }

    func machine(withID id: UUID) -> Machine? {
        listedMachines.first { $0.id == id }
    }

    /// Where a terminal or a quick action connects for this machine, and how
    /// it signs in. `signIn` is nil when no password is known yet, so it has
    /// to be asked for; it's read again each time a connection is made, so a
    /// password typed since is the one used.
    ///
    /// nil when there's nothing to connect to: the machine has no SSH, or
    /// it's one of the demo's, which are folders on this Mac. The window
    /// check can have a server of its own for those, started for the purpose
    /// (see `DemoMode.terminalServer`); their made-up addresses are never dialed.
    func terminalLogin(for machine: Machine) -> (connection: SavedSSHConnection, signIn: (() -> SSHAuthenticationMethod)?)? {
        guard let connection = machine.sshConnection else { return nil }
        if demo != nil {
            #if DEBUG
            guard let server = DemoMode.terminalServer else { return nil }
            return (server.connection(for: machine), { server.authentication })
            #else
            return nil
            #endif
        }
        guard password(for: machine, kind: .ssh) != nil else { return (connection, nil) }
        let username = connection.username
        return (connection, { [weak self] in
            .passwordBased(username: username, password: self?.password(for: machine, kind: .ssh) ?? "")
        })
    }

    /// Leaves something for a terminal window that's about to open with this
    /// number on its request. If no window takes it, it's let go of.
    func leave(_ start: TerminalStart, for token: UUID) {
        terminalStarts[token] = start
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.terminalStarts.removeValue(forKey: token)?.discard()
        }
    }

    func takeStart(for token: UUID) -> TerminalStart? {
        terminalStarts.removeValue(forKey: token)
    }

    /// Holds a terminal, shell and all, for the tab about to open with it.
    /// If no tab takes it, it's hung up.
    func handOver(_ terminal: TerminalModel) {
        let token = terminal.request.token
        movingTerminals[token] = terminal
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.movingTerminals.removeValue(forKey: token)?.shutDown()
        }
    }

    func takeMovingTerminal(for token: UUID) -> TerminalModel? {
        movingTerminals.removeValue(forKey: token)
    }

    /// How many terminals have a shell open, and quick actions a command running.
    var busyTerminalCount: Int {
        terminals.allObjects.count { $0.phase == .connected }
            + quickActions.allObjects.count { $0.run?.isRunning == true }
    }

    /// Opens the Mac's own Terminal with an SSH session to the machine, for
    /// whoever would rather work there: it has their keys and settings.
    func openInMacTerminal(_ machine: Machine) {
        guard let connection = machine.sshConnection else { return }
        var parts = URLComponents()
        parts.scheme = "ssh"
        parts.user = connection.username.isEmpty ? nil : connection.username
        parts.host = status.address(of: machine)
        if connection.port != SSHService.defaultPort { parts.port = connection.port }
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }

    // MARK: Dock

    private func updateDockBadge() {
        // Called on every progress tick, so the Dock is only told of a new count.
        let active = queue.activeCount
        let label = active > 0 ? String(active) : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    // MARK: Backups

    /// Adds the machines and favorites in a backup made on the iPhone.
    /// Returns a sentence saying what happened.
    func importBackup(from url: URL) -> Result<String, Error> {
        do {
            let backup = try AppBackup.read(from: url)
            let addedMachines: Int
            if let saved = backup.machines {
                addedMachines = machines.restore(saved)
            } else {
                addedMachines = machines.restoreLegacy(
                    smb: backup.smbConnections ?? [],
                    ssh: backup.sshConnections ?? []
                )
            }
            let addedFavorites = favorites.restore(backup.favoriteFolders ?? [])
            let addedSnippets = snippets.restore(snippets: backup.snippets, folders: backup.snippetFolders)
            return .success(Self.importSummary(machines: addedMachines, favorites: addedFavorites, snippets: addedSnippets))
        } catch {
            return .failure(error)
        }
    }

    static func importSummary(machines: Int, favorites: Int, snippets: Int) -> String {
        guard machines > 0 || favorites > 0 || snippets > 0 else {
            return "Everything in this backup is already here."
        }
        var parts: [String] = []
        if machines > 0 { parts.append(machines == 1 ? "1 machine" : "\(machines) machines") }
        if favorites > 0 { parts.append(favorites == 1 ? "1 favorite" : "\(favorites) favorites") }
        if snippets > 0 { parts.append(snippets == 1 ? "1 snippet" : "\(snippets) snippets") }
        return """
        Added \(ListFormatter.localizedString(byJoining: parts)).

        Backups never hold passwords, so you'll be asked for each machine's password the first time you connect. \
        The iPhone's settings in the backup were left out: the Mac app has its own.
        """
    }
}
