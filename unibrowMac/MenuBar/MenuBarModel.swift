import AppKit
import Combine
import SwiftUI

/// Runs the menu bar's items and keeps track of their switches.
///
/// A script runs on this Mac (`MenuBarScripts`). A machine's command runs the
/// way a quick action does, in its login shell on the shared connection, but
/// with no window: `sudo` is asked to say when it wants a password
/// (`QuickActionRun.answersPasswords`), and the password is asked for here.
/// It's never saved. A server whose key hasn't been trusted yet is turned
/// down, since there's no window to show its key in.
@MainActor
final class MenuBarModel: ObservableObject {
    /// What the last item that ran came to, for the line in the menu.
    struct LastRun: Equatable {
        let title: String
        let succeeded: Bool
        let date: Date
    }

    /// How a command run for an item ended.
    enum Outcome {
        /// It ran: `exitCode` is nil when it couldn't (and `problem` says why).
        case ended(exitCode: Int?, output: String, problem: String?)
        /// Stopped from the menu, or turned away without a word (a check).
        case stopped
        /// A password was asked for and the question cancelled.
        case cancelled
    }

    /// What has to be asked before a machine's command can go on.
    enum PasswordQuestion {
        /// The machine's SSH password: none is saved, or it was turned down.
        case signIn(Machine, refused: Bool)
        /// `sudo` wants the password of the account on the machine.
        case sudo(Machine, title: String, wrongBefore: Bool)
    }

    struct PasswordAnswer {
        let password: String
        /// For a sign-in: kept in the Keychain. A `sudo` password never is.
        let remember: Bool
    }

    /// Whether each switch is on, as its check last said or, without a
    /// check, as Unibrow last left it. Missing when nobody knows.
    @Published private(set) var isOn: [UUID: Bool] = [:]
    /// The items running now.
    @Published private(set) var running: Set<UUID> = []
    @Published private(set) var lastRun: LastRun?

    /// Asks for a password. The window check answers by itself.
    var askForPassword: (PasswordQuestion) async -> PasswordAnswer? = { await MenuBarAlerts.ask($0) }
    /// Shows why a run failed. The window check notes it instead.
    var showFailure: (_ title: String, _ problem: String?, _ output: String) -> Void = { MenuBarAlerts.showFailure(title: $0, problem: $1, output: $2) }

    let items: MenuBarItemsStore
    private let defaults: UserDefaults
    /// The machine commands running, so the menu can stop them.
    private var remoteRuns: [UUID: QuickActionRun] = [:]
    private var checking: Set<UUID> = []
    private var lastRefresh: Date?
    private var observations: Set<AnyCancellable> = []

    /// Switches without a check, as Unibrow last left them.
    static let switchesKey = "menu_bar_switches"

    init(items: MenuBarItemsStore, defaults: UserDefaults = .standard) {
        self.items = items
        self.defaults = defaults
        let remembered = defaults.dictionary(forKey: Self.switchesKey) as? [String: Bool] ?? [:]
        for (key, on) in remembered {
            if let id = UUID(uuidString: key) { isOn[id] = on }
        }
        // Each time the menu opens, the switches with a check look again.
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] notification in
                guard let menu = notification.object as? NSMenu, MenuBarMenu.isOurs(menu) else { return }
                self?.refreshAll()
            }
            .store(in: &observations)
        // An item that's changed or gone forgets what was known of it.
        items.$items
            .dropFirst()
            .sink { [weak self] newItems in self?.forgetChanged(newItems) }
            .store(in: &observations)
    }

    private var app: AppModel { .shared }

    // MARK: Running

    /// Runs the item, or stops it when it's running and can be stopped.
    func choose(_ item: MenuBarItem) {
        if running.contains(item.id) {
            stop(item)
            return
        }
        Task { await perform(item) }
    }

    /// Whether choosing the item again while it runs can stop it. A script
    /// can't be: macOS runs it, and gives no way to.
    func canStop(_ item: MenuBarItem) -> Bool {
        if case .machine = item.place { return true }
        return false
    }

    func stop(_ item: MenuBarItem) {
        remoteRuns[item.id]?.stop()
    }

    /// Runs what the item does: a switch turns on when it's off (or nobody
    /// knows) and off when it's on.
    func perform(_ item: MenuBarItem) async {
        guard !running.contains(item.id) else { return }
        let turningOn = !(item.isToggle && isOn[item.id] == true)
        var command = turningOn ? item.run : item.turnOff
        if item.isQuickAction {
            guard let snippet = item.quickAction else {
                lastRun = LastRun(title: item.title, succeeded: false, date: .now)
                showFailure(item.title, "That quick action has been deleted, or isn't a quick action any more. Remove it in Settings → Menu Bar.", "")
                return
            }
            command = snippet.command
        }
        running.insert(item.id)
        let outcome = await execute(command, at: item.place, title: item.title, quietly: false, itemID: item.id)
        running.remove(item.id)

        guard case .ended(let exitCode, let output, let problem) = outcome else { return }
        let succeeded = exitCode == 0
        lastRun = LastRun(title: item.title, succeeded: succeeded, date: .now)
        if item.isToggle, succeeded, !item.hasCheck {
            remember(turningOn, for: item)
        }
        if item.hasCheck {
            await refresh(item)
        } else if item.isToggle, succeeded {
            isOn[item.id] = turningOn
        }
        if !succeeded {
            showFailure(item.title, problem, output)
        }
    }

    /// Asks each switch that has a check whether it's on. Not more than once
    /// every couple of seconds, however often the menu opens.
    func refreshAll() {
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < 2 { return }
        lastRefresh = .now
        for item in items.items where item.hasCheck {
            Task { await refresh(item) }
        }
    }

    /// Runs the switch's check, without asking anything: one that would
    /// need a password says nothing, and what was known is kept.
    func refresh(_ item: MenuBarItem) async {
        guard item.hasCheck, !checking.contains(item.id) else { return }
        checking.insert(item.id)
        defer { checking.remove(item.id) }
        let outcome = await execute(item.check, at: item.place, title: item.title, quietly: true, itemID: nil)
        // The item may have changed while it was asked.
        guard items.item(withID: item.id)?.check == item.check else { return }
        if case .ended(let exitCode?, _, _) = outcome {
            isOn[item.id] = exitCode == 0
        }
    }

    private func execute(_ command: String, at place: MenuBarItem.Place, title: String, quietly: Bool, itemID: UUID?) async -> Outcome {
        switch place {
        case .script(let name):
            let result = await MenuBarScripts.run(name, arguments: ShellWords.split(command))
            return .ended(exitCode: result.exitCode, output: result.output, problem: result.problem)
        case .machine(let id):
            return await run(command, onMachine: id, title: title, quietly: quietly, itemID: itemID)
        }
    }

    /// Runs a command on a machine. `quietly` asks nothing: no password, no
    /// `sudo` (for a switch's check, which runs each time the menu opens).
    private func run(_ command: String, onMachine id: UUID, title: String, quietly: Bool, itemID: UUID?) async -> Outcome {
        guard let machine = app.machine(withID: id) else {
            return .ended(exitCode: nil, output: "", problem: "That machine isn't in Unibrow any more.")
        }
        guard let login = app.terminalLogin(for: machine) else {
            let problem = app.demo != nil
                ? "The demo machines are folders on this Mac, so there's nothing to run a command on."
                : "\(machine.name) isn't set up for SSH any more."
            return .ended(exitCode: nil, output: "", problem: problem)
        }
        if login.signIn == nil {
            if quietly { return .stopped }
            guard let answer = await askForPassword(.signIn(machine, refused: false)) else { return .cancelled }
            app.setPassword(answer.password, for: machine, kind: .ssh, remember: answer.remember)
        }

        var askedAgain = false
        while true {
            guard let login = app.terminalLogin(for: machine), let signIn = login.signIn else { return .cancelled }
            let run = QuickActionRun(
                snippet: SSHSnippet(name: title, command: command),
                machineName: machine.name,
                connection: login.connection,
                pool: app.pool,
                answeringPasswords: true,
                authentication: signIn
            )
            // Wide enough that nothing it prints is wrapped for a window.
            run.resize(columns: 160, rows: 48)

            var keyWasNew = false
            var passwordCancelled = false
            // There's no window to show a new key in.
            let keys = run.$pendingHostKey.sink { [weak run] challenge in
                guard challenge != nil else { return }
                keyWasNew = true
                Task { run?.resolveHostKey(trusted: false) }
            }
            run.onPasswordPrompt = { [weak self, weak run] count in
                guard let self, let run else { return }
                if quietly {
                    run.stop()
                    return
                }
                Task {
                    if let answer = await self.askForPassword(.sudo(machine, title: title, wrongBefore: count > 1)) {
                        run.typePassword(answer.password)
                    } else {
                        passwordCancelled = true
                        run.stop()
                    }
                }
            }
            if let itemID { remoteRuns[itemID] = run }
            run.start()

            var ended = run.state
            for await state in run.$state.values {
                ended = state
                if state != .connecting, state != .running { break }
            }
            keys.cancel()
            if let itemID { remoteRuns[itemID] = nil }
            let output = run.output
            let refused = run.signInWasRefused
            run.close()

            switch ended {
            case .finished(let exitCode):
                let problem = exitCode == 0 ? nil : "It ended with exit code \(exitCode)."
                return .ended(exitCode: exitCode, output: output, problem: problem)
            case .failed(let message):
                if keyWasNew {
                    let problem = "Unibrow hasn't been told to trust \(machine.name)'s key yet. Open a terminal on it once and choose Trust."
                    return .ended(exitCode: nil, output: "", problem: problem)
                }
                if refused, !quietly, !askedAgain {
                    askedAgain = true
                    guard let answer = await askForPassword(.signIn(machine, refused: true)) else { return .cancelled }
                    app.setPassword(answer.password, for: machine, kind: .ssh, remember: answer.remember)
                    continue
                }
                return .ended(exitCode: nil, output: output, problem: message)
            case .stopped, .connecting, .running:
                return passwordCancelled ? .cancelled : .stopped
            }
        }
    }

    // MARK: Switches without a check

    private func remember(_ on: Bool, for item: MenuBarItem) {
        var remembered = defaults.dictionary(forKey: Self.switchesKey) as? [String: Bool] ?? [:]
        remembered[item.id.uuidString] = on
        defaults.set(remembered, forKey: Self.switchesKey)
    }

    /// Forgets whether a switch is on once it's changed: what turned it on
    /// before may not be what does now.
    private var known: [UUID: MenuBarItem] = [:]

    private func forgetChanged(_ newItems: [MenuBarItem]) {
        let byID = Dictionary(uniqueKeysWithValues: newItems.map { ($0.id, $0) })
        var remembered = defaults.dictionary(forKey: Self.switchesKey) as? [String: Bool] ?? [:]
        for id in Array(isOn.keys) {
            let now = byID[id]
            let before = known[id]
            if now == nil || (before.map { !Self.sameCommands($0, now!) } ?? false) {
                isOn[id] = nil
                remembered[id.uuidString] = nil
            }
        }
        defaults.set(remembered, forKey: Self.switchesKey)
        known = byID
        for item in newItems where item.hasCheck && isOn[item.id] == nil {
            Task { await refresh(item) }
        }
    }

    private static func sameCommands(_ one: MenuBarItem, _ other: MenuBarItem) -> Bool {
        one.place == other.place && one.kind == other.kind && one.quickActionID == other.quickActionID
            && one.run == other.run && one.turnOff == other.turnOff && one.check == other.check
    }

    /// Called once the app has started: what the switches are now.
    func start() {
        known = Dictionary(uniqueKeysWithValues: items.items.map { ($0.id, $0) })
        refreshAll()
    }
}
