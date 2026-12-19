import AppKit
import Combine
import SwiftUI

/// Everything the Mac app's windows share: the saved machines, whether they
/// answer, the SSH connections, favorites, the transfer queue, the files
/// open in other apps and the chosen app icon.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let machines: MachinesStore
    let status = MachineStatusStore()
    let pool = SSHConnectionPool()
    let favorites = FavoriteFoldersStore()
    let queue = TransferQueue()
    let editing: EditSessions
    let dockIcon = DockIconController()

    /// Set in demo mode, to open places without a server.
    private(set) var demo: DemoContent?

    /// The open browser windows.
    let browsers = NSHashTable<BrowserModel>.weakObjects()
    /// Asks whichever window is listening to open one of the app's other
    /// windows, which only a view can do.
    let windowRequests = PassthroughSubject<OtherWindow, Never>()

    enum OtherWindow {
        case transfers, settings
    }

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

    /// Opens Terminal with an SSH session to the machine. The Mac app has no
    /// terminal of its own yet.
    func openInTerminal(_ machine: Machine) {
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
        let active = queue.activeCount
        NSApp.dockTile.badgeLabel = active > 0 ? String(active) : nil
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
            return .success(Self.importSummary(machines: addedMachines, favorites: addedFavorites))
        } catch {
            return .failure(error)
        }
    }

    static func importSummary(machines: Int, favorites: Int) -> String {
        guard machines > 0 || favorites > 0 else {
            return "Everything in this backup is already here."
        }
        var parts: [String] = []
        if machines > 0 { parts.append(machines == 1 ? "1 machine" : "\(machines) machines") }
        if favorites > 0 { parts.append(favorites == 1 ? "1 favorite" : "\(favorites) favorites") }
        return """
        Added \(parts.joined(separator: " and ")).

        Backups never hold passwords, so you'll be asked for each machine's password the first time you connect. \
        Terminal snippets and the iPhone's settings in the backup were left out: the Mac app doesn't use them yet.
        """
    }
}
