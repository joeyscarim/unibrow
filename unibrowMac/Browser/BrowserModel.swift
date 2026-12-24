import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// How a window's file list is ordered. Folders always come first.
/// How a window shows the open folder: a grid of icons, or a list with columns.
enum FileViewStyle: String {
    case icons, list
}

struct FileSort: Equatable {
    enum Key: String {
        case name, size, kind, modified
    }

    var key: Key = .name
    var ascending = true

    func sorted(_ entries: [RemoteFileEntry]) -> [RemoteFileEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let order: ComparisonResult
            switch key {
            case .name:
                order = .orderedSame
            case .size:
                order = Self.compare(lhs.size ?? -1, rhs.size ?? -1)
            case .kind:
                order = FileKinds.kind(of: lhs).localizedStandardCompare(FileKinds.kind(of: rhs))
            case .modified:
                order = Self.compare(lhs.modificationDate ?? .distantPast, rhs.modificationDate ?? .distantPast)
            }
            if order != .orderedSame {
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
            // Like Finder: ignores case, and IMG_9 comes before IMG_10.
            let byName = lhs.name.localizedStandardCompare(rhs.name)
            return key == .name && !ascending ? byName == .orderedDescending : byName == .orderedAscending
        }
    }

    private static func compare<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : (lhs > rhs ? .orderedDescending : .orderedSame)
    }
}

/// One browser window: where it is, what's listed there, and everything that
/// can be done to it.
@MainActor
final class BrowserModel: ObservableObject {
    enum Phase: Equatable {
        /// Nothing chosen in the sidebar yet.
        case empty
        case connecting(String)
        case loading
        case loaded
        case failed(String)
        /// Waiting for a password to be typed.
        case needsPassword(String)
    }

    struct Location: Codable, Hashable {
        var machineID: UUID
        var placeID: String
        /// Empty means wherever the place starts (a share's top, the home
        /// folder over SFTP), which is known once connected.
        var path: String
    }

    struct PasswordRequest: Identifiable {
        let id = UUID()
        let machine: Machine
        let kind: MachinesStore.PasswordKind
        /// Why it's being asked for again, if it is.
        let message: String?
        /// Where to go once it's given. nil when it wasn't asked for to
        /// open a place: whatever asked is waiting for the answer.
        let location: Location?
    }

    /// Something that takes a while, shown at the bottom of the window.
    struct Activity: Identifiable {
        let id = UUID()
        var title: String
        var cancel: (() -> Void)?
    }

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// What Copy To… is about to copy, and the small browser its sheet picks
    /// a folder with.
    struct CopyRequest: Identifiable {
        let id = UUID()
        let entries: [RemoteFileEntry]
        let chooser: BrowserModel

        /// Where Copy Here would put them: the folder selected in the
        /// chooser's list, or else the one it has open.
        var destination: CopyDestination? {
            guard chooser.isBrowsing, let session = chooser.session, var folder = chooser.location else { return nil }
            var name = chooser.title
            if chooser.selection.count == 1, let selected = chooser.selection.first, selected.isDirectory {
                folder.path = selected.path
                name = selected.name
            }
            return CopyDestination(location: folder, folderName: name, machineName: session.machineName, connector: session.connector)
        }
    }

    /// A folder to copy things into, in any place.
    struct CopyDestination {
        let location: Location
        let folderName: String
        let machineName: String
        let connector: PlaceConnector
    }

    static let hiddenFilesKey = "mac_show_hidden_files"
    /// The view last chosen, which a new window starts with.
    static let viewStyleKey = "mac_view_style"
    /// Opening a file bigger than this in another app asks first, since the
    /// whole file is downloaded to do it.
    static let largeFileSize: Int64 = 200 * 1024 * 1024
    /// Quick Look needs the whole file on this Mac, so it stops here.
    static let largestPreview: Int64 = 1024 * 1024 * 1024

    let app: AppModel

    @Published var sidebarSelection: SidebarItem?
    @Published private(set) var phase: Phase = .empty
    @Published private(set) var location: Location?
    /// What the list shows: filtered and sorted.
    @Published private(set) var entries: [RemoteFileEntry] = []
    @Published var selection: [RemoteFileEntry] = []
    @Published var sort = FileSort() {
        didSet {
            guard sort != oldValue else { return }
            allEntries = sort.sorted(allEntries)
            applyFilter()
        }
    }
    @Published var filter = "" {
        didSet { if filter != oldValue { applyFilter() } }
    }
    /// Each window has its own; the last one chosen is remembered for the next.
    @Published var viewStyle: FileViewStyle {
        didSet {
            if viewStyle != oldValue { UserDefaults.standard.set(viewStyle.rawValue, forKey: Self.viewStyleKey) }
        }
    }
    @Published var showsHiddenFiles: Bool {
        didSet {
            guard showsHiddenFiles != oldValue else { return }
            UserDefaults.standard.set(showsHiddenFiles, forKey: Self.hiddenFilesKey)
            applyFilter()
        }
    }

    @Published var hostKeyChallenge: SSHHostKeyChallenge?
    @Published var passwordRequest: PasswordRequest? {
        didSet {
            // The sheet went without a password being given.
            if let waiter = passwordWaiter, waiter.request != passwordRequest?.id {
                passwordWaiter = nil
                waiter.continuation.resume(returning: nil)
            }
        }
    }
    @Published var notice: Notice?
    @Published private(set) var activity: Activity?
    @Published var isNamingNewFolder = false
    /// The machine form, when it's showing: for a new machine or an edit.
    @Published var machineForm: MachineFormRequest?
    /// The Copy To sheet, when it's showing. Its chooser's connection is
    /// closed when the sheet goes.
    @Published var copyRequest: CopyRequest? {
        didSet {
            if let oldValue, oldValue.id != copyRequest?.id { oldValue.chooser.shutDown() }
        }
    }
    @Published var previewURL: URL? {
        didSet {
            if let oldValue, oldValue != previewURL { TemporaryFiles.removeCopy(at: oldValue, under: TemporaryFiles.previews) }
        }
    }
    /// The list starts renaming this row, then clears it.
    @Published var renamingPath: String?
    /// The list selects and scrolls to this row once it's there, then clears it.
    @Published var revealPath: String?

    /// A folder is being read, which the path bar shows with a spinner.
    @Published private(set) var isListing = false

    /// The terminal this tab is, if it's a terminal tab. A tab is files or a
    /// terminal and stays that way: the other kind opens in a tab of its own.
    @Published private(set) var shownTerminal: TerminalModel?
    /// The machines whose pane is showing under this tab's files. Going to
    /// another machine's files hides it, and coming back shows it again.
    @Published private var panesShown: Set<UUID> = []
    /// The snippet editor, opened from a terminal's toolbar.
    @Published var newSnippet: SnippetDraft?

    @Published private var history: [Location] = []
    @Published private var historyIndex = -1

    /// The window, for sheets. Set by the window's view.
    weak var window: NSWindow? {
        didSet {
            guard window !== oldValue else { return }
            shownTerminal?.window = window
            for terminal in paneTerminals.values { terminal.window = window }
        }
    }

    /// In a sheet's small browser, which has no tabs.
    let isChooser: Bool
    /// The pane takes the keyboard when it next appears: when it's asked
    /// for, not when the tab comes back to its machine.
    private(set) var paneTakesKeyboard = false

    private(set) var session: PlaceSession?
    /// The sidebar row the window last selected by itself, so that change
    /// isn't taken for a click.
    private var syncedSidebarItem: SidebarItem?
    /// The row for what the tab shows, which the sidebar goes back to when a
    /// click opens something in another tab instead.
    private var shownItem: SidebarItem?
    /// Everything in the folder, sorted. Filtering keeps the order, so typing
    /// in the filter doesn't sort it again.
    private var allEntries: [RemoteFileEntry] = []
    private var loadTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    /// Whatever is waiting for the password sheet's answer, and which
    /// request it's waiting on.
    private var passwordWaiter: (request: UUID, continuation: CheckedContinuation<String?, Never>)?
    private var observations: Set<AnyCancellable> = []
    /// The shells in the pane under the files, one a machine at most, kept
    /// while it's hidden.
    private var paneTerminals: [UUID: TerminalModel] = [:]
    /// What each shell says changed, passed on so the toolbar, the sidebar
    /// and the menus keep up; and for a pane, its shell ending.
    private var terminalObservations: [ObjectIdentifier: Set<AnyCancellable>] = [:]

    /// - Parameter isChooser: true for the small browser a sheet picks a
    ///   folder with, which isn't a window of its own.
    init(isChooser: Bool = false) {
        app = .shared
        self.isChooser = isChooser
        showsHiddenFiles = UserDefaults.standard.bool(forKey: Self.hiddenFilesKey)
        viewStyle = UserDefaults.standard.string(forKey: Self.viewStyleKey).flatMap(FileViewStyle.init(rawValue:)) ?? .list
        if !isChooser { app.browsers.add(self) }

        app.queue.ended
            .sink { [weak self] job in self?.transferEnded(job) }
            .store(in: &observations)
        app.machines.$machines
            .dropFirst()
            .sink { [weak self] machines in self?.machinesChanged(machines) }
            .store(in: &observations)
    }

    // MARK: - Where it is

    var machine: Machine? {
        guard let location else { return nil }
        return machine(withID: location.machineID)
    }

    private func machine(withID id: UUID) -> Machine? {
        app.demo?.machine(withID: id) ?? app.machines.machine(withID: id)
    }

    /// The folder's name, for the window's title, or the terminal's.
    var title: String {
        if let shownTerminal { return shownTerminal.title }
        guard let location, let session else {
            return machine?.name ?? "Unibrow"
        }
        let name = RemotePath.name(of: location.path)
        if !name.isEmpty { return name }
        return session.isShare ? session.placeTitle : "/"
    }

    var subtitle: String {
        if let shownTerminal { return shownTerminal.subtitle }
        guard let session else { return "" }
        return session.machineName == session.address ? session.address : "\(session.machineName) — \(session.address)"
    }

    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex >= 0 && historyIndex < history.count - 1 }

    var canGoUp: Bool {
        guard let location, phase == .loaded else { return false }
        return location.path != "/"
    }

    /// True once a folder is showing, so things can be done in it.
    var isBrowsing: Bool {
        session != nil && location != nil && phase == .loaded
    }

    /// The open folder as the machine's own disk has it, for a terminal
    /// opened from this window to start in. Over SFTP that's the path shown.
    /// In a share it's only known once a copy the machine did by itself has
    /// found where the share is (see `remember`); until then nil, and the
    /// terminal starts in the home folder.
    var terminalFolder: String? {
        guard isBrowsing, let location, let place = machine?.place(withID: location.placeID) else { return nil }
        switch place {
        case .sftp:
            return location.path
        case .share(let share):
            guard let root = share.localPath?.trimmingCharacters(in: .whitespaces), !root.isEmpty else { return nil }
            return DirectTransferScripts.join(root, location.path)
        }
    }

    /// The folder's parts for the path bar: a name and the path it goes to.
    var pathParts: [(name: String, path: String)] {
        guard let location, let session, !location.path.isEmpty else { return [] }
        var parts = [(name: session.isShare ? session.placeTitle : "/", path: "/")]
        var path = ""
        for name in location.path.split(separator: "/") {
            path += "/" + name
            parts.append((String(name), path))
        }
        return parts
    }

    // MARK: - Getting around

    /// Opens a sidebar row: here, or in a new tab. A terminal is always a
    /// new tab unless this one has nothing in it yet, and so is a place
    /// chosen in a terminal tab. `inNewTab` is for a ⌘-click.
    func open(_ item: SidebarItem, inNewTab: Bool = false) {
        // The window moved the selection itself, to show where it is.
        let wasSynced = item == syncedSidebarItem
        syncedSidebarItem = nil
        if wasSynced { return }

        let isTerminal = if case .terminal = item { true } else { false }
        let isEmpty = shownItem == nil && shownTerminal == nil && location == nil
        if !isChooser, inNewTab || (!isEmpty && (isTerminal || shownTerminal != nil)) {
            openInNewTab(item)
            restoreSidebarSelection()
            return
        }
        shownItem = item
        switch item {
        case .place(let machineID, let placeID):
            go(to: Location(machineID: machineID, placeID: placeID, path: ""))
        case .terminal(let machineID):
            showTerminal(on: machineID)
        case .favorite(let id):
            guard let favorite = app.favorites.favorites.first(where: { $0.id == id }) else { return }
            let path = "/" + FavoriteFolder.normalized(favorite.path)
            go(to: Location(machineID: favorite.machineID, placeID: favorite.placeID, path: path))
        }
    }

    func go(to target: Location, addToHistory: Bool = true) {
        // A terminal tab never turns into files.
        guard shownTerminal == nil else {
            app.requestWindow(.tab(.location(target)))
            return
        }
        // Coming back to a machine whose pane is open shows it, but leaves
        // the keyboard with the files.
        paneTakesKeyboard = false
        load(target, addToHistory: addToHistory)
    }

    /// Shows what a new tab was opened for.
    func start(with item: SidebarItem) {
        syncedSidebarItem = nil
        open(item)
        if sidebarSelection != item, shownItem == item {
            syncedSidebarItem = item
            sidebarSelection = item
        }
    }

    /// The sidebar row was deselected: by a ⌘-click on it, which opens it in
    /// a new tab, or a click beside the rows. Either way it's selected again.
    func sidebarCleared(inNewTab: Bool) {
        guard !isChooser, let shownItem else { return }
        if inNewTab { openInNewTab(shownItem) }
        restoreSidebarSelection()
    }

    /// Opens a sidebar row in a tab next to this one: a terminal starts in
    /// the folder that's open here, if it's on the same machine.
    func openInNewTab(_ item: SidebarItem) {
        if case .terminal(let machineID) = item {
            app.requestWindow(.tab(.terminal(newTerminalRequest(on: machineID))))
        } else {
            app.requestWindow(.tab(.item(item)))
        }
    }

    /// A new shell on the machine, which goes to the folder that's open here
    /// if it's on that machine.
    func newTerminalRequest(on machineID: UUID) -> TerminalRequest {
        if location?.machineID == machineID, let folder = terminalFolder, let machine = machine(withID: machineID) {
            return TerminalWindows.request(for: machine, in: folder)
        }
        return TerminalRequest(machineID: machineID)
    }

    /// Puts the sidebar's selection back on what the tab shows, once the
    /// click that moved it is over.
    private func restoreSidebarSelection() {
        Task { @MainActor [weak self] in
            guard let self, self.sidebarSelection != self.shownItem else { return }
            self.syncedSidebarItem = self.shownItem
            self.sidebarSelection = self.shownItem
        }
    }

    /// Selects a row for what the tab shows, without it being taken for a click.
    private func select(_ item: SidebarItem?) {
        shownItem = item
        guard sidebarSelection != item else { return }
        syncedSidebarItem = item
        sidebarSelection = item
    }

    /// Reads a folder.
    private func load(_ target: Location, addToHistory: Bool) {
        loadTask?.cancel()
        resolveHostKey(trusted: false)
        loadTask = Task { await navigate(to: target, addToHistory: addToHistory, isRetry: false) }
    }

    func goInto(_ path: String) {
        guard let location else { return }
        go(to: Location(machineID: location.machineID, placeID: location.placeID, path: path))
    }

    func goUp() {
        guard canGoUp, let location else { return }
        let leaving = location.path
        goInto(RemotePath.parent(of: location.path))
        revealPath = leaving
    }

    func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
        go(to: history[historyIndex], addToHistory: false)
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        go(to: history[historyIndex], addToHistory: false)
    }

    func reload() {
        guard let location else { return }
        load(location, addToHistory: false)
    }

    /// Tries the place in the sidebar again, after a failure.
    func retry() {
        if let location {
            go(to: location, addToHistory: false)
        } else if let sidebarSelection {
            open(sidebarSelection)
        }
    }

    /// Closes the connection and the shells, when the window closes.
    func shutDown() {
        for machineID in Array(paneTerminals.keys) { closePane(on: machineID) }
        if let shownTerminal { stopWatching(shownTerminal) }
        shownTerminal?.shutDown()
        loadTask?.cancel()
        workTask?.cancel()
        reloadTask?.cancel()
        resolveHostKey(trusted: false)
        passwordRequest = nil
        previewURL = nil
        closeSession()
    }

    private func navigate(to target: Location, addToHistory: Bool, isRetry: Bool) async {
        guard let machine = machine(withID: target.machineID) else {
            fail(PlaceError.noMachine.localizedDescription, at: target)
            return
        }
        guard let place = machine.place(withID: target.placeID) else {
            fail(PlaceError.notSetUp.localizedDescription, at: target)
            return
        }

        if session?.machineID != target.machineID || session?.placeID != target.placeID {
            closeSession()
            allEntries = []
            entries = []
            selection = []
            location = Location(machineID: target.machineID, placeID: target.placeID, path: "")

            let kind: MachinesStore.PasswordKind = if case .share = place { .smb } else { .ssh }
            let password: String
            if app.demo != nil {
                password = ""
            } else if let known = app.password(for: machine, kind: kind) {
                password = known
            } else {
                phase = .needsPassword(machine.name)
                passwordRequest = PasswordRequest(machine: machine, kind: kind, message: nil, location: target)
                return
            }

            phase = .connecting(machine.name)
            do {
                let opened: PlaceSession
                if let demo = app.demo {
                    opened = try demo.session(for: place, on: machine)
                } else {
                    opened = try await PlaceSession.open(
                        place, on: machine, password: password, pool: app.pool,
                        askToTrust: { [weak self] challenge in await self?.askToTrust(challenge) ?? false }
                    )
                }
                guard !Task.isCancelled else {
                    await opened.fileSystem.close()
                    return
                }
                session = opened
            } catch {
                guard !Task.isCancelled else { return }
                let shareName: String? = if case .share(let share) = place { share.name } else { nil }
                let failure = ConnectFailure.describe(error, isShare: kind == .smb, shareName: shareName)
                if failure.isSignIn {
                    phase = .needsPassword(machine.name)
                    passwordRequest = PasswordRequest(machine: machine, kind: kind, message: failure.message, location: target)
                } else {
                    phase = .failed(failure.message)
                }
                return
            }
        }

        guard !Task.isCancelled, let session else { return }
        let path = target.path.isEmpty ? session.startPath : target.path
        let resolved = Location(machineID: target.machineID, placeID: target.placeID, path: path)
        let hadListing = location == resolved || (location?.path.isEmpty == false && phase == .loaded)
        if !hadListing { phase = .loading }
        isListing = true
        defer { isListing = false }

        do {
            let listed = try await session.fileSystem.contentsOfDirectory(at: path)
            guard !Task.isCancelled else { return }
            // Paths are built from names, whatever the server says they are.
            allEntries = sort.sorted(listed.compactMap { entry in
                RemotePath.isSafeName(entry.name) ? entry.moved(to: RemotePath.join(path, entry.name)) : nil
            })
            if location != resolved {
                location = resolved
                selection = []
                if !filter.isEmpty { filter = "" }
            }
            applyFilter()
            if let path = revealPath {
                // Select what was just made, renamed or left. The list scrolls to it.
                if let revealed = entries.first(where: { $0.path == path }) {
                    selection = [revealed]
                } else {
                    revealPath = nil
                }
            }
            phase = .loaded
            if addToHistory { record(resolved) }
            syncSidebar(to: resolved)
        } catch {
            guard !Task.isCancelled else { return }
            if !isRetry, error.endsTransfer {
                // The connection went quiet while the window sat open: make a
                // new one and try once more.
                closeSession()
                await navigate(to: resolved, addToHistory: addToHistory, isRetry: true)
                return
            }
            let message = FileErrorMessage.describe(error)
            if hadListing, location?.path.isEmpty == false, !error.endsTransfer {
                // Still somewhere sensible: stay there and say what went wrong.
                phase = .loaded
                notice = Notice(title: "“\(RemotePath.name(of: path))” couldn't be opened.", message: message)
            } else {
                fail(message, at: resolved)
            }
        }
    }

    private func fail(_ message: String, at target: Location) {
        location = target
        allEntries = []
        entries = []
        selection = []
        phase = .failed(message)
    }

    private func record(_ place: Location) {
        guard history.indices.contains(historyIndex) ? history[historyIndex] != place : true else { return }
        history.removeSubrange((historyIndex + 1)...)
        history.append(place)
        historyIndex = history.count - 1
    }

    private func syncSidebar(to place: Location) {
        guard shownTerminal == nil else { return }
        // A favorite stays selected only while the window is in its folder.
        if case .favorite(let id) = sidebarSelection,
           let favorite = app.favorites.favorites.first(where: { $0.id == id }),
           favorite.matches(machineID: place.machineID, placeID: place.placeID, path: place.path) {
            shownItem = sidebarSelection
            return
        }
        select(.place(machineID: place.machineID, placeID: place.placeID))
    }

    private func closeSession() {
        guard let old = session else { return }
        session = nil
        Task { await old.fileSystem.close() }
    }

    private func machinesChanged(_ machines: [Machine]) {
        guard app.demo == nil else { return }
        // A shell on a machine that was deleted, or that no longer has SSH.
        let hasSSH = { (id: UUID) in machines.first { $0.id == id }?.appearsInTerminal == true }
        for machineID in Array(paneTerminals.keys) where !hasSSH(machineID) {
            closePane(on: machineID)
        }
        if let shownTerminal, !hasSSH(shownTerminal.request.machineID) {
            stopWatching(shownTerminal)
            shownTerminal.shutDown()
            self.shownTerminal = nil
            select(nil)
        }
        guard let location else { return }
        // The machine was deleted, or the place turned off, while it was open.
        if machines.first(where: { $0.id == location.machineID })?.place(withID: location.placeID) == nil {
            loadTask?.cancel()
            closeSession()
            self.location = nil
            allEntries = []
            entries = []
            selection = []
            history = []
            historyIndex = -1
            select(nil)
            phase = .empty
        }
    }

    // MARK: - Terminals

    /// The tab's shell on a machine, if it has one: the terminal it is, or
    /// the one in its pane.
    func terminal(on machineID: UUID) -> TerminalModel? {
        if let shownTerminal, shownTerminal.request.machineID == machineID { return shownTerminal }
        return paneTerminals[machineID]
    }

    /// The terminal the window's keys go to: the one this tab is, or the
    /// pane's while it has the keyboard. nil while the files have it.
    var keyboardTerminal: TerminalModel? {
        if let shownTerminal { return shownTerminal }
        if let paneTerminal, paneTerminal.hasKeyboard { return paneTerminal }
        return nil
    }

    /// Makes this tab a terminal on the machine. Only a tab that has nothing
    /// in it yet becomes one; a request is for a new tab's shell, which may
    /// start with something.
    func showTerminal(on machineID: UUID, request: TerminalRequest? = nil) {
        guard shownTerminal == nil, location == nil else { return }
        adopt(TerminalModel(request: request ?? TerminalRequest(machineID: machineID)))
    }

    /// Makes this tab the terminal: a new one, or one with a shell already
    /// open that's moved here from another tab's pane.
    func adopt(_ terminal: TerminalModel) {
        guard shownTerminal == nil, location == nil else { return terminal.shutDown() }
        terminal.window = window
        shownTerminal = terminal
        watch(terminal, inPane: false)
        select(.terminal(machineID: terminal.request.machineID))
    }

    private func watch(_ terminal: TerminalModel, inPane: Bool) {
        var watching: Set<AnyCancellable> = [
            terminal.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
        ]
        if inPane {
            // A pane's shell that ends by itself (`exit`) takes the pane with
            // it. One that failed stays, to say why.
            let machineID = terminal.request.machineID
            terminal.$phase
                .dropFirst()
                .filter { $0 == .ended(nil) }
                .sink { [weak self, weak terminal] _ in
                    DispatchQueue.main.async {
                        guard let self, let terminal, self.paneTerminals[machineID] === terminal, terminal.hasConnected else { return }
                        self.closePane(on: machineID)
                    }
                }
                .store(in: &watching)
        }
        terminalObservations[ObjectIdentifier(terminal)] = watching
    }

    private func stopWatching(_ terminal: TerminalModel) {
        terminalObservations[ObjectIdentifier(terminal)] = nil
    }

    // MARK: The pane under the files

    /// The shell showing in the pane under the files, if it's showing.
    var paneTerminal: TerminalModel? {
        guard shownTerminal == nil, let machineID = location?.machineID, panesShown.contains(machineID) else { return nil }
        return paneTerminals[machineID]
    }

    /// Whether the files showing are on a machine a shell can be opened on.
    var canShowPane: Bool {
        shownTerminal == nil && machine?.appearsInTerminal == true
    }

    /// Shows the pane with a shell on the machine whose files are showing,
    /// and gives it the keyboard; or hides it, leaving the shell open. The
    /// first time, the shell starts in the open folder.
    func togglePane() {
        if paneTerminal != nil { return hidePane() }
        guard canShowPane, let machine else { return }
        if paneTerminals[machine.id] == nil {
            let terminal = TerminalModel(request: newTerminalRequest(on: machine.id))
            terminal.window = window
            paneTerminals[machine.id] = terminal
            watch(terminal, inPane: true)
        }
        paneTakesKeyboard = true
        panesShown.insert(machine.id)
        // Already in the window when the tab never let it go.
        paneTerminals[machine.id]?.focus()
    }

    func hidePane() {
        guard let pane = paneTerminal else { return }
        let hadKeyboard = pane.hasKeyboard
        panesShown.remove(pane.request.machineID)
        pane.hasKeyboard = false
        if hadKeyboard { focusFiles() }
    }

    /// Ends the pane's shell and closes the pane.
    func closePaneShell() {
        guard let pane = paneTerminal else { return }
        let hadKeyboard = pane.hasKeyboard
        closePane(on: pane.request.machineID)
        if hadKeyboard { focusFiles() }
    }

    private func closePane(on machineID: UUID) {
        panesShown.remove(machineID)
        guard let terminal = paneTerminals.removeValue(forKey: machineID) else { return }
        stopWatching(terminal)
        terminal.shutDown()
    }

    /// Types the way to the open folder in the pane's shell.
    func paneGoToFolder() {
        guard let pane = paneTerminal, pane.canType, let folder = terminalFolder else { return }
        pane.session?.send(Array(TerminalWindows.changeFolder(to: folder).utf8))
        pane.focus()
    }

    /// Whether the pane's shell can be sent to the open folder.
    var paneCanGoToFolder: Bool {
        paneTerminal?.canType == true && terminalFolder != nil
    }

    /// Takes the pane's shell out to a tab of its own, as it is: the same
    /// connection, and what was on its screen.
    func movePaneToNewTab() {
        guard let pane = paneTerminal else { return }
        let machineID = pane.request.machineID
        panesShown.remove(machineID)
        paneTerminals[machineID] = nil
        stopWatching(pane)
        pane.window = nil
        pane.hasKeyboard = false
        app.handOver(pane)
        focusFiles()
        // The view leaves this window before the tab takes it, so this
        // window letting go of it doesn't take it from the tab.
        Task { @MainActor [app] in
            let deadline = ContinuousClock.now + .seconds(2)
            while pane.view?.window != nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            app.requestWindow(.tab(.moved(pane.request)))
        }
    }

    /// Gives the keyboard back to the files: the list or the icons.
    private func focusFiles() {
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, let content = window.contentView else { return }
            if let files = Self.firstView(in: content, where: { $0 is FileTableView || $0 is FileIconCollectionView }) {
                window.makeFirstResponder(files)
            }
        }
    }

    private static func firstView(in view: NSView, where matches: (NSView) -> Bool) -> NSView? {
        if matches(view), !view.isHiddenOrHasHiddenAncestor { return view }
        for subview in view.subviews {
            if let found = firstView(in: subview, where: matches) { return found }
        }
        return nil
    }

    private func applyFilter() {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        entries = allEntries.filter { entry in
            if !showsHiddenFiles, entry.isHidden || entry.name.hasPrefix(".") { return false }
            return needle.isEmpty || entry.name.localizedCaseInsensitiveContains(needle)
        }
        // Keep what's still there selected.
        let paths = Set(entries.map(\.path))
        let kept = selection.filter { paths.contains($0.path) }
        if kept.count != selection.count { selection = kept }
    }

    // MARK: - Passwords and server keys

    func submitPassword(_ password: String, remember: Bool, for request: PasswordRequest) {
        app.setPassword(password, for: request.machine, kind: request.kind, remember: remember)
        if let waiter = passwordWaiter, waiter.request == request.id {
            passwordWaiter = nil
            passwordRequest = nil
            waiter.continuation.resume(returning: password)
            return
        }
        passwordRequest = nil
        if let location = request.location { go(to: location) }
    }

    /// Asks for a machine's password with the sheet, and waits for it. nil
    /// if the sheet was cancelled.
    private func askForPassword(of machine: Machine, kind: MachinesStore.PasswordKind, message: String?) async -> String? {
        await sheetIsClear()
        let request = PasswordRequest(machine: machine, kind: kind, message: message, location: nil)
        return await withCheckedContinuation { continuation in
            passwordWaiter = (request.id, continuation)
            passwordRequest = request
        }
    }

    /// Waits for whatever sheet the window has up to be gone. A window
    /// shows one at a time, and one asked for while another is still on its
    /// way out (as the Copy To sheet is when a copy starts by asking for a
    /// password) may never be shown at all.
    private func sheetIsClear() async {
        let deadline = ContinuousClock.now + .seconds(3)
        while window?.attachedSheet != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    #if DEBUG
    /// For the window check: asks for a machine's SSH password the way
    /// getting a direct copy ready does. The made-up machines never need one.
    func askForSSHPassword(of machine: Machine) async -> String? {
        await askForPassword(of: machine, kind: .ssh, message: nil)
    }
    #endif

    /// Asks for the password again, from the "couldn't connect" screen.
    func askForPassword() {
        guard let location, let machine = machine(withID: location.machineID),
              let place = machine.place(withID: location.placeID) else { return }
        let kind: MachinesStore.PasswordKind = if case .share = place { .smb } else { .ssh }
        passwordRequest = PasswordRequest(machine: machine, kind: kind, message: nil, location: location)
    }

    func resolveHostKey(trusted: Bool) {
        hostKeyChallenge = nil
        hostKeyContinuation?.resume(returning: trusted)
        hostKeyContinuation = nil
    }

    private func askToTrust(_ challenge: SSHHostKeyChallenge) async -> Bool {
        resolveHostKey(trusted: false)
        return await withCheckedContinuation { continuation in
            hostKeyContinuation = continuation
            hostKeyChallenge = challenge
        }
    }

    // MARK: - Opening files

    func open(_ entry: RemoteFileEntry) {
        if entry.isDirectory {
            goInto(entry.path)
        } else {
            openInApp(entry)
        }
    }

    /// Shows the selected file in Quick Look, downloading a copy first.
    func quickLook() {
        guard let session, let entry = selection.first(where: { !$0.isDirectory && !$0.isSpecial }) else { return }
        if let size = entry.size, size > Self.largestPreview {
            notice = Notice(
                title: "“\(entry.name)” is too big to preview.",
                message: "Quick Look needs the whole file on this Mac first, and this one is \(FileKinds.size(size)). Download it instead."
            )
            return
        }
        let connector = session.connector
        run("Getting “\(entry.name)” ready to preview…", failure: "“\(entry.name)” couldn't be previewed.") {
            let copy = try await TemporaryCopy.fetch(entry, from: connector, under: TemporaryFiles.previews, forPreview: true)
            self.previewURL = copy.url
        }
    }

    /// Downloads a copy and opens it in another app. Saving there uploads it.
    func openInApp(_ entry: RemoteFileEntry, with application: URL? = nil) {
        guard let session, !entry.isDirectory, !entry.isSpecial else { return }
        let connector = session.connector
        let place = session.machineName
        Task {
            if let size = entry.size, size > Self.largeFileSize {
                let proceed = await confirm(
                    title: "Open “\(entry.name)”?",
                    message: "It's \(FileKinds.size(size)), and all of it is downloaded to this Mac before it opens.",
                    button: "Download and Open"
                )
                guard proceed else { return }
            }
            run("Opening “\(entry.name)”…", failure: "“\(entry.name)” couldn't be opened.") {
                try await self.app.editing.open(entry, from: connector, placeName: place, with: application)
            }
        }
    }

    // MARK: - Uploading

    /// Asks which files to upload into the open folder.
    func chooseFilesToUpload() {
        guard isBrowsing, let location else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        panel.message = "Choose files and folders to upload to “\(title)”."
        let folder = location.path
        present(panel) { [weak self] urls in
            self?.upload(urls, into: folder)
        }
    }

    private enum ConflictChoice {
        case replace, keepBoth, skip
    }

    /// Something about to be put in a folder on a server.
    private struct Arrival {
        /// What it's called where it comes from.
        let name: String
        let isFolder: Bool
        /// It's in that very folder already, so the copy gets a number in
        /// its name without asking.
        var isAlreadyThere = false
        /// Taking the place of a folder deletes the one that's there,
        /// rather than adding to it: how a machine copying by itself does it.
        var replacingDeletesFolder = false
        /// The transfer that puts it at a path there, replacing what's at
        /// that path or not.
        let job: (_ path: String, _ replace: Bool) -> TransferJob
    }

    /// Queues an upload of each file or folder into `folder`, asking what to
    /// do about names that are already there.
    func upload(_ urls: [URL], into folder: String) {
        guard let session, !urls.isEmpty else { return }
        let connector = session.connector
        let fileSystem = session.fileSystem
        let arrivals = urls.map { url in
            Arrival(
                name: url.lastPathComponent,
                isFolder: (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            ) { path, replace in
                TransferJob(
                    request: .init(
                        source: .localFolder(url.deletingLastPathComponent(), name: "This Mac"),
                        sourcePath: "/" + url.lastPathComponent,
                        destination: connector,
                        destinationPath: path,
                        replaceExisting: replace
                    ),
                    direction: .upload
                )
            }
        }
        Task {
            do {
                try await queue(arrivals, into: folder, on: fileSystem, key: connector.key)
            } catch {
                notice = Notice(title: "Couldn't upload to “\(RemotePath.name(of: folder))”.", message: FileErrorMessage.describe(error))
            }
        }
    }

    /// Queues each arrival into `folder`, asking what to do about names that
    /// are already there. Throws if the folder can't be read.
    ///
    /// - Parameters:
    ///   - folderName: names the folder in those questions, when it isn't
    ///     the one this window is showing.
    ///   - key: the `PlaceConnector.key` of the place the folder is in.
    private func queue(
        _ arrivals: [Arrival],
        into folder: String,
        named folderName: String? = nil,
        on fileSystem: any RemoteFileSystem,
        key: String
    ) async throws {
        let listed = try await fileSystem.contentsOfDirectory(at: folder)
        // Servers differ on whether "A.txt" and "a.txt" are one file, so
        // either way of telling counts as taken.
        var taken = Set(listed.map { $0.name.lowercased() })
        for job in app.queue.jobs where !job.state.isOver && job.request.destination.key == key
            && RemotePath.parent(of: job.request.destinationPath) == folder {
            taken.insert(job.name.lowercased())
        }

        var forAll: ConflictChoice?
        for (index, arrival) in arrivals.enumerated() {
            // Written the way the server keeps names. One it can't hold
            // at all goes on as it is, and the transfer says why it failed.
            var name = (try? fileSystem.nameForNewItem(arrival.name)) ?? arrival.name
            var replace = false

            if taken.contains(name.lowercased()) {
                let choice: ConflictChoice
                if arrival.isAlreadyThere {
                    choice = .keepBoth
                } else if let forAll {
                    choice = forAll
                } else {
                    let answer = await askAboutConflict(
                        name: name, isFolder: arrival.isFolder, in: folderName,
                        merges: !arrival.replacingDeletesFolder, othersLeft: arrivals.count - index - 1
                    )
                    choice = answer.choice
                    if answer.forAll { forAll = choice }
                }
                switch choice {
                case .skip:
                    continue
                case .replace:
                    replace = true
                    // Replacing or merging has to name what's there
                    // exactly as the server has it, accents included.
                    if let there = listed.first(where: { $0.name == name }) { name = there.name }
                case .keepBoth:
                    name = await FileNames.available(for: name, isFolder: arrival.isFolder) { taken.contains($0.lowercased()) }
                }
            }
            taken.insert(name.lowercased())
            app.queue.add(arrival.job(RemotePath.join(folder, name), replace))
        }
    }

    private func askAboutConflict(
        name: String,
        isFolder: Bool,
        in folderName: String?,
        merges: Bool,
        othersLeft: Int
    ) async -> (choice: ConflictChoice, forAll: Bool) {
        let alert = NSAlert()
        alert.messageText = folderName.map { "“\(name)” is already in “\($0)”." } ?? "“\(name)” is already in this folder."
        if !isFolder {
            alert.informativeText = "Replacing it can't be undone."
        } else if !merges {
            alert.informativeText = "Replacing deletes the folder that's there, and everything in it, once the new one has arrived. That can't be undone. (Copying through this Mac can merge the two instead.)"
        } else if folderName == nil {
            alert.informativeText = "Merging adds what's in your folder to the one on the server. Files with the same name are replaced, which can't be undone."
        } else {
            alert.informativeText = "Merging adds what's in the folder you're copying to the one that's there. Files with the same name are replaced, which can't be undone."
        }
        alert.addButton(withTitle: isFolder && merges ? "Merge" : "Replace")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Skip")
        if othersLeft > 0 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Do the same for the rest"
        }
        let response = await show(alert)
        let choice: ConflictChoice = switch response {
        case .alertFirstButtonReturn: .replace
        case .alertSecondButtonReturn: .keepBoth
        default: .skip
        }
        return (choice, alert.suppressionButton?.state == .on)
    }

    // MARK: - Downloading

    static var downloadsFolder: URL {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        // In the sandbox that's a link in the app's own space to the real
        // folder. Use the real one, so Show in Finder goes to the right place.
        return folder.resolvingSymlinksInPath()
    }

    /// Downloads what's selected to the Downloads folder.
    func downloadSelection() {
        download(selection, to: Self.downloadsFolder)
    }

    /// Asks where to put what's selected, then downloads it there.
    func chooseFolderAndDownload() {
        let chosen = selection.filter { !$0.isSpecial }
        guard !chosen.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Download Here"
        panel.message = chosen.count == 1 ? "Choose where to put “\(chosen[0].name)”." : "Choose where to put \(chosen.count) items."
        present(panel) { [weak self] urls in
            guard let folder = urls.first else { return }
            self?.download(chosen, to: folder)
        }
    }

    /// Queues a download of each entry into `folder`. A name that's taken
    /// there gets a number, the way Safari does it: nothing is replaced.
    func download(_ chosen: [RemoteFileEntry], to folder: URL) {
        guard let session else { return }
        let connector = session.connector
        var claimed = Set(app.queue.jobs.filter { !$0.state.isOver }.compactMap { $0.localURL?.standardizedFileURL.path })

        for entry in chosen where !entry.isSpecial {
            var name = entry.name
            if isTaken(name, in: folder, claimed: claimed) {
                for number in 2...9_999 {
                    let candidate = FileNames.numbered(entry.name, number, isFolder: entry.isDirectory)
                    if !isTaken(candidate, in: folder, claimed: claimed) {
                        name = candidate
                        break
                    }
                }
            }
            let destination = folder.appendingPathComponent(name)
            claimed.insert(destination.standardizedFileURL.path)
            let job = TransferJob(
                request: .init(
                    source: connector,
                    sourcePath: entry.path,
                    destination: .localFolder(folder, name: folder.lastPathComponent),
                    destinationPath: "/" + name,
                    replaceExisting: false
                ),
                direction: .download,
                localURL: destination
            )
            app.queue.add(job)
        }
    }

    private func isTaken(_ name: String, in folder: URL, claimed: Set<String>) -> Bool {
        let url = folder.appendingPathComponent(name)
        return claimed.contains(url.standardizedFileURL.path) || FileManager.default.fileExists(atPath: url.path)
    }

    /// Downloads something dragged to Finder. It's put together in the app's
    /// temporary space and moved to where it was dropped once it's whole, so
    /// Finder never shows half a file.
    func downloadForDrag(_ promised: PromisedEntry, to destination: URL) async throws {
        let staging = try TemporaryFiles.makeFolder(under: TemporaryFiles.drags)
        let job = TransferJob(
            request: .init(
                source: promised.connector,
                sourcePath: promised.path,
                destination: .localFolder(staging, name: destination.deletingLastPathComponent().lastPathComponent),
                destinationPath: "/" + destination.lastPathComponent,
                replaceExisting: false
            ),
            direction: .download,
            localURL: destination
        )
        job.finishing = {
            try await DragDelivery.move(staging.appendingPathComponent(destination.lastPathComponent), to: destination)
        }
        app.queue.add(job)
        switch await job.waitUntilOver() {
        case .finished:
            try? FileManager.default.removeItem(at: staging)
        case .failed(let message):
            // What arrived stays where it is, so trying again from the
            // Transfers window carries on. It's cleared out at the next launch.
            throw DragDelivery.Failure(message: message)
        default:
            try? FileManager.default.removeItem(at: staging)
            throw CancellationError()
        }
    }

    // MARK: - Copying to another place

    /// Copy To…: asks where to put what's selected.
    func chooseWhereToCopy() {
        let chosen = selection.filter { !$0.isSpecial }
        guard isBrowsing, !chosen.isEmpty else { return }
        let chooser = BrowserModel(isChooser: true)
        // Start where the last copy went, if that place is still set up.
        if let last = app.lastCopyDestination, machine(withID: last.machineID)?.place(withID: last.placeID) != nil {
            chooser.go(to: last)
        }
        copyRequest = CopyRequest(entries: chosen, chooser: chooser)
    }

    /// Copy Here: closes the sheet and queues a copy of each thing into the
    /// folder it chose, asking what to do about names that are already there.
    ///
    /// The copies go through this Mac, each on connections of its own, so
    /// they carry on whatever the windows do next. With `directly`, the
    /// machine the things are on is asked to send them itself instead,
    /// where that can be done (see `whyNotDirectly(to:)`).
    func copyToChosenFolder(directly: Bool = false) {
        guard let session, let request = copyRequest, let destination = request.destination else { return }
        let copy = PendingCopy(
            entries: request.entries,
            source: session.connector,
            sourceMachineID: session.machineID,
            sourcePlaceID: session.placeID,
            destination: destination
        )
        let folder = destination.location.path

        // A folder can't go inside itself. Said in the sheet, which stays
        // up for another folder to be chosen.
        let inside = copy.isWithinOnePlace ? request.entries.filter { $0.isDirectory && RemotePath.isInside(folder, folder: $0.path) } : []
        guard inside.isEmpty else {
            request.chooser.notice = Notice(
                title: inside.count == 1
                    ? "“\(inside[0].name)” can't be copied into itself."
                    : "\(inside.count) of these folders can't be copied into themselves.",
                message: "Choose a folder that isn't inside \(inside.count == 1 ? "it" : "them")."
            )
            return
        }

        copyRequest = nil
        app.lastCopyDestination = destination.location
        let isDirect = directly && whyNotDirectly(to: destination) == nil
        run("Getting ready to copy…", failure: "Couldn't copy to “\(destination.folderName)”.") {
            if isDirect {
                try await self.copyDirectly(copy)
            } else {
                try await self.copyThroughThisMac(copy)
            }
        }
    }

    /// A copy the sheet asked for, on its way to the queue.
    private struct PendingCopy {
        let entries: [RemoteFileEntry]
        /// The place they're in.
        let source: PlaceConnector
        let sourceMachineID: UUID
        let sourcePlaceID: String
        let destination: CopyDestination

        var folder: String { destination.location.path }
        var isWithinOnePlace: Bool { source.key == destination.connector.key }

        /// One of them arriving in that folder, for the queue to name.
        func arrival(of entry: RemoteFileEntry, job: @escaping (_ path: String, _ replace: Bool) -> TransferJob) -> Arrival {
            Arrival(
                name: entry.name,
                isFolder: entry.isDirectory,
                isAlreadyThere: isWithinOnePlace && RemotePath.parent(of: entry.path) == folder,
                job: job
            )
        }

        /// Where one of them comes from and goes to, as the Transfers list
        /// and the queue see it, whichever way it's copied.
        func request(for entry: RemoteFileEntry, at path: String, replace: Bool) -> TransferJob.Request {
            .init(
                source: source,
                sourcePath: entry.path,
                destination: destination.connector,
                destinationPath: path,
                replaceExisting: replace
            )
        }
    }

    private func copyThroughThisMac(_ copy: PendingCopy) async throws {
        let arrivals = copy.entries.map { entry in
            copy.arrival(of: entry) { path, replace in
                TransferJob(request: copy.request(for: entry, at: path, replace: replace), direction: .copy)
            }
        }
        // The sheet's connection closed with it, so this looks at the
        // folder on one of its own.
        try await withFolder(of: copy) { fileSystem in
            try await self.queue(arrivals, into: copy.folder, named: copy.destination.folderName, on: fileSystem, key: copy.destination.connector.key)
        }
    }

    /// Runs `work` with a connection of its own to the place being copied
    /// to, and closes it afterwards.
    private func withFolder<Result>(
        of copy: PendingCopy,
        _ work: (any RemoteFileSystem) async throws -> Result
    ) async throws -> Result {
        let fileSystem = try await copy.destination.connector.open()
        do {
            let result = try await work(fileSystem)
            await fileSystem.close()
            return result
        } catch {
            await fileSystem.close()
            throw error
        }
    }

    // MARK: - Copying directly

    /// Whether Copy To last sent things directly, which its sheet starts with.
    static let copiesDirectlyKey = "mac_copy_directly"

    /// Whether the machine this window is on could send what's here by
    /// itself: it has SSH set up.
    var canSendDirectly: Bool {
        machine?.ssh != nil
    }

    /// Why a copy to `destination` can't be left to the machine the things
    /// are on, or nil if it can be tried. One machine sends to another over
    /// SSH, so both need it. A copy that stays on one machine needs it once.
    func whyNotDirectly(to destination: CopyDestination) -> String? {
        guard let from = machine, from.ssh != nil else {
            return "\(machine?.name ?? "This machine") isn't set up for SSH in Unibrow."
        }
        guard let to = machine(withID: destination.location.machineID) else {
            return "That machine isn't in the list any more."
        }
        if to.id != from.id, to.ssh == nil {
            return "\(to.name) isn't set up for SSH in Unibrow, so \(from.name) can't send to it by itself."
        }
        return nil
    }

    /// Ways a direct copy stops short of the queue without anything having
    /// gone wrong.
    private enum Detour: Error {
        /// It can't be done directly, and the person chose the other way.
        case throughThisMac
        case backedOut
    }

    private func copyDirectly(_ copy: PendingCopy) async throws {
        do {
            try await queueDirectly(copy)
        } catch Detour.throughThisMac {
            activity?.title = "Getting ready to copy…"
            try await copyThroughThisMac(copy)
        } catch Detour.backedOut {
            // Nothing was started.
        }
    }

    /// Gets the machine the things are on ready to send them itself, then
    /// queues a copy of each.
    ///
    /// Everything that needs a person happens here, before the queue: the
    /// machines' SSH passwords and keys, where a share is on its machine's
    /// disk, and letting one machine sign in to the other. A copy in the
    /// queue has nobody to ask.
    private func queueDirectly(_ copy: PendingCopy) async throws {
        guard let from = machine(withID: copy.sourceMachineID), let fromPlace = from.place(withID: copy.sourcePlaceID),
              let to = machine(withID: copy.destination.location.machineID),
              let toPlace = to.place(withID: copy.destination.location.placeID),
              let first = copy.entries.first else {
            throw PlaceError.noMachine
        }
        let isOneMachine = from.id == to.id

        var opened: [MachineShell] = []
        defer { for shell in opened { shell.close() } }
        activity?.title = "Connecting to \(from.name)…"
        let sender = try await openShell(on: from) { opened.append($0) }
        var receiver = sender
        if !isOneMachine {
            activity?.title = "Connecting to \(to.name)…"
            receiver = try await openShell(on: to) { opened.append($0) }
        }

        // Where the folders are on the machines' own disks. What each one
        // shows here should be there, or it's the wrong folder.
        activity?.title = "Checking \(isOneMachine ? from.name : "\(from.name) and \(to.name)")…"
        let shown = try await withFolder(of: copy) { fileSystem in
            try await fileSystem.contentsOfDirectory(at: copy.folder).map(\.name)
        }
        let destinationFolder = try await pathOnDisk(of: copy.folder, in: toPlace, on: to, shell: receiver, holding: shown, toAddTo: true)
        let sourceOnDisk = try await pathOnDisk(
            of: RemotePath.parent(of: first.path), in: fromPlace, on: from, shell: sender,
            holding: copy.entries.map(\.name), toAddTo: false
        )

        var route: DirectTransferScripts.Destination?
        if !isOneMachine {
            guard let connection = to.sshConnection else { throw PlaceError.notSetUp }
            route = .init(username: connection.username, host: connection.host, port: connection.port, hosts: connection.candidateHosts)
        }
        guard let senderConnector = shellConnector(for: from),
              let receiverConnector = isOneMachine ? senderConnector : shellConnector(for: to) else {
            throw PlaceError.notSetUp
        }
        func request(for entry: RemoteFileEntry, named name: String, replace: Bool, by route: DirectTransferScripts.Destination?) -> DirectCopy.Request {
            DirectCopy.Request(
                source: senderConnector,
                sourcePath: DirectTransferScripts.join(sourceOnDisk, entry.name),
                destination: isOneMachine ? nil : receiverConnector,
                route: route,
                destinationFolder: destinationFolder,
                name: name,
                isFolder: entry.isDirectory,
                replace: replace,
                modified: entry.isDirectory ? nil : entry.modificationDate
            )
        }

        // Is the first of them where the machine was told it is, and can
        // the one machine sign in to the other?
        let asking = request(for: first, named: first.name, replace: false, by: route)
        var check = try await DirectCopy.check(asking, on: sender.shell, measuring: false)
        guard check.sourceIsThere else {
            try await offerThisMac(
                "\(from.name) can't find “\(first.name)” on its own disk.",
                "It was looked for at \(asking.sourcePath). \(from.name) may keep it somewhere other than it shows here, or under a name that's spelled differently on its disk."
                    + (sender.isMac ? "\n\n" + DirectCopy.macDiskAccessHint : "")
            )
        }
        if check.needsKey {
            try await askToSetUpKey(from: from, to: to)
            activity?.title = "Letting \(from.name) sign in to \(to.name)…"
            do {
                try await DirectCopy.setUpKey(on: sender.shell, named: from.name, for: receiver.shell, named: to.name)
                check = try await DirectCopy.check(asking, on: sender.shell, measuring: false)
            } catch {
                try Task.checkCancellation()
                try await offerThisMac("Couldn't let \(from.name) sign in to \(to.name).", FileErrorMessage.describe(error))
            }
            if check.login != .ok {
                try await offerThisMac(
                    "\(from.name) still can't sign in to \(to.name).",
                    Self.loginTrouble(check, from: from, to: to, route: route)
                        + " \(to.name) may not let keys sign in, or may keep them somewhere other than ~/.ssh/authorized_keys."
                )
            }
        }
        switch check.login {
        case .ok:
            break
        case .noSSH:
            try await offerThisMac("\(from.name) can't send files by itself.", "The ssh command isn't installed on \(from.name).")
        case .failed:
            try await offerThisMac("\(from.name) can't reach \(to.name).", Self.loginTrouble(check, from: from, to: to, route: route))
        }
        // The address that answered goes first from now on, so each copy
        // doesn't wait on the ones that didn't.
        if let host = check.host, let hosts = route?.candidateHosts, hosts.contains(host) {
            route?.host = host
            route?.hosts = [host] + hosts.filter { $0 != host }
        }
        let settled = route

        activity?.title = "Getting ready to copy…"
        let arrivals = copy.entries.map { entry in
            var arrival = copy.arrival(of: entry) { path, replace in
                TransferJob(
                    request: copy.request(for: entry, at: path, replace: replace),
                    direction: .copy,
                    direct: request(for: entry, named: RemotePath.name(of: path), replace: replace, by: settled)
                )
            }
            arrival.replacingDeletesFolder = true
            return arrival
        }
        try await withFolder(of: copy) { fileSystem in
            try await self.queue(arrivals, into: copy.folder, named: copy.destination.folderName, on: fileSystem, key: copy.destination.connector.key)
        }
    }

    /// What `ssh` said when one machine couldn't sign in to the other, and
    /// the addresses it tried.
    private static func loginTrouble(_ check: DirectCopy.Check, from: Machine, to: Machine, route: DirectTransferScripts.Destination?) -> String {
        var details: [String] = []
        if case .failed(let said) = check.login { details = said }
        let hosts = route?.candidateHosts ?? []
        // Each address's own line when there are several, else the last.
        let said = hosts.count > 1 ? details.joined(separator: "\n") : details.last ?? ""
        return (said.isEmpty ? "" : "\(said)\n\n")
            + "\(from.name) connects to \(to.name) at \(hosts.joined(separator: ", then "))."
    }

    /// A machine's shell, open for getting a direct copy ready.
    private struct OpenShell {
        let shell: MachineShell
        /// A Mac keeps SSH out of some folders, which is worth saying when
        /// one can't be used.
        let isMac: Bool
    }

    /// A shell on a machine, for getting a direct copy ready. It asks for
    /// the SSH password, and about the server's key, as a window would, and
    /// makes sure the machine is one that can run the scripts.
    ///
    /// - Parameter keep: handed the shell as soon as it's open, to close
    ///   when the getting ready is over, however it ends.
    private func openShell(on machine: Machine, keep: (MachineShell) -> Void) async throws -> OpenShell {
        let shell = try await connectShell(to: machine)
        keep(shell)
        do {
            let system = try await DirectCopy.system(of: shell, named: machine.name)
            return OpenShell(shell: shell, isMac: system == "Darwin")
        } catch {
            try Task.checkCancellation()
            try await offerThisMac("Can't copy directly with \(machine.name).", FileErrorMessage.describe(error))
        }
    }

    private func connectShell(to machine: Machine) async throws -> MachineShell {
        if let demo = app.demo {
            guard let connector = demo.shell(for: machine) else { throw PlaceError.notSetUp }
            return try await connector.open()
        }
        guard let connection = machine.sshConnection else { throw PlaceError.notSetUp }
        var complaint: String?
        while true {
            var password = complaint == nil ? app.password(for: machine, kind: .ssh) : nil
            if password == nil {
                password = await askForPassword(of: machine, kind: .ssh, message: complaint)
            }
            guard let password else { throw Detour.backedOut }
            do {
                return try await ShellConnector.ssh(connection, password: password, pool: app.pool) { [weak self] challenge in
                    await self?.sheetIsClear()
                    return await self?.askToTrust(challenge) ?? false
                }.open()
            } catch {
                try Task.checkCancellation()
                let failure = ConnectFailure.describe(error, isShare: false, shareName: nil)
                guard failure.isSignIn else {
                    try await offerThisMac("Couldn't connect to \(machine.name) over SSH.", failure.message)
                }
                complaint = failure.message
            }
        }
    }

    /// How a copy in the queue reaches a machine's shell: on its own, with
    /// the password as it is now and nobody to ask about a server's key.
    private func shellConnector(for machine: Machine) -> ShellConnector? {
        if let demo = app.demo { return demo.shell(for: machine) }
        guard let connection = machine.sshConnection else { return nil }
        return .ssh(connection, password: app.password(for: machine, kind: .ssh) ?? "", pool: app.pool)
    }

    /// Where `folder`, in a place, is on the machine's own disk.
    ///
    /// Over SFTP that's the path itself, unless the machine gives SFTP a
    /// view of its own. A share is somewhere on the disk that only the
    /// machine knows: it's asked, and what it says is checked by looking
    /// there for `names`, which the folder shows here. If the machine can't
    /// say, or was wrong, the person is asked instead, and a folder that
    /// checks out is remembered.
    ///
    /// - Parameter toAddTo: the folder is being copied into, so whoever SSH
    ///   signs in as has to be able to add to it.
    private func pathOnDisk(
        of folder: String,
        in place: MachinePlace,
        on machine: Machine,
        shell: OpenShell,
        holding names: [String],
        toAddTo: Bool
    ) async throws -> String {
        if let demo = app.demo {
            // A made-up machine's places are folders on this Mac.
            guard let made = demo.folder(for: place, on: machine)?.path else { throw PlaceError.notSetUp }
            return DirectTransferScripts.join(made, folder)
        }
        guard case .share(let share) = place else {
            // What's being copied is looked for when the machine is asked
            // whether it can send it. The folder it's going to is looked at here.
            guard toAddTo else { return folder }
            switch try await DirectCopy.look(at: folder, expecting: names, on: shell.shell) {
            case .ok:
                return folder
            case .readOnly, .closed:
                try await offerThisMac(cantUse: folder, on: machine, shell, toAddTo: true, isShare: false)
            case .notThere:
                try await offerThisMac(
                    "\(machine.name) keeps that folder somewhere else on its own disk.",
                    "Unibrow sees it at \(folder) over SFTP. Signed in over SSH, \(machine.name) has no folder there with the same things in it, so it can't be told where to put the copy."
                )
            }
        }

        var root: String?
        if let known = share.localPath?.trimmingCharacters(in: .whitespaces), !known.isEmpty {
            root = known
        } else {
            root = try await DirectCopy.folder(ofShare: share.name, on: shell.shell)
        }
        var tried: String?
        while true {
            if let root {
                let path = DirectTransferScripts.join(root, folder)
                switch try await DirectCopy.look(at: path, expecting: names, on: shell.shell) {
                case .ok:
                    remember(root, for: share, on: machine)
                    return path
                case .readOnly where !toAddTo:
                    remember(root, for: share, on: machine)
                    return path
                case .readOnly, .closed:
                    try await offerThisMac(cantUse: path, on: machine, shell, toAddTo: toAddTo, isShare: true)
                case .notThere:
                    tried = path
                }
            }
            root = try await askWhereShareIs(share, on: machine, tried: tried, suggesting: root)
        }
    }

    /// The folder is where it should be, but whoever SSH signs in as can't
    /// use it for this.
    private func offerThisMac(cantUse path: String, on machine: Machine, _ shell: OpenShell, toAddTo: Bool, isShare: Bool) async throws -> Never {
        let user = machine.ssh?.username ?? ""
        let who = user.isEmpty ? "The account SSH signs in with" : "“\(user)”"
        try await offerThisMac(
            toAddTo ? "\(machine.name) can't add to that folder over SSH." : "\(machine.name) can't read that folder over SSH.",
            "\(who) isn't allowed to \(toAddTo ? "write to" : "look in") \(path) there\(isShare ? ", though the share may let you" : "")."
                + (shell.isMac ? "\n\n" + DirectCopy.macDiskAccessHint : "")
        )
    }

    /// Keeps the folder a share is in on its machine, for next time.
    private func remember(_ folder: String, for share: SMBShare, on machine: Machine) {
        guard share.localPath != folder,
              var saved = app.machines.machine(withID: machine.id),
              let index = saved.smb?.shares.firstIndex(where: { $0.id == share.id }) else { return }
        saved.smb?.shares[index].localPath = folder
        app.machines.update(saved)
    }

    /// Asks where a share is on its machine's own disk. Returns the folder
    /// typed, or leaves by a `Detour`.
    private func askWhereShareIs(_ share: SMBShare, on machine: Machine, tried: String?, suggesting: String?) async throws -> String {
        var note = ""
        while true {
            let alert = NSAlert()
            alert.messageText = "Where is “\(share.displayName)” on \(machine.name)?"
            let lead = tried.map { "Unibrow looked in \($0) on \(machine.name) and didn't find what the share shows there." }
                ?? "\(machine.name) didn't say where it keeps this share."
            alert.informativeText = "\(lead) To copy directly, enter the folder that “\(share.name)” shares on \(machine.name) itself, such as /srv/\(share.name).\(note)"
            let field = NSTextField(string: suggesting ?? "")
            field.placeholderString = "/srv/\(share.name)"
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Copy Directly")
            alert.addButton(withTitle: "Copy Through This Mac")
            alert.addButton(withTitle: "Cancel")
            switch await show(alert) {
            case .alertFirstButtonReturn:
                let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if typed.hasPrefix("/") { return typed }
                note = "\n\nThat has to be a whole path, starting with a slash."
            case .alertSecondButtonReturn:
                throw Detour.throughThisMac
            default:
                throw Detour.backedOut
            }
        }
    }

    /// Says what setting up a key does and asks whether to. Returns on a
    /// yes, and leaves by a `Detour` otherwise.
    private func askToSetUpKey(from: Machine, to: Machine) async throws {
        let user = to.ssh?.username ?? ""
        let account = user.isEmpty ? "you" : "“\(user)”"
        let alert = NSAlert()
        alert.messageText = "Let \(from.name) sign in to \(to.name)?"
        alert.informativeText = """
        To send things there itself, \(from.name) has to be able to sign in to \(to.name) over SSH, and it can't yet.

        Setting up makes a key on \(from.name), if it hasn't made one before (~/.ssh/unibrow_transfers_ed25519), and adds it to ~/.ssh/authorized_keys on \(to.name). \
        From then on, anyone who can use your account on \(from.name) can also sign in to \(to.name) as \(account), so only do this between machines you trust equally. \
        To undo it, remove that line from authorized_keys on \(to.name).
        """
        alert.addButton(withTitle: "Set Up and Copy Directly")
        alert.addButton(withTitle: "Copy Through This Mac")
        alert.addButton(withTitle: "Cancel")
        switch await show(alert) {
        case .alertFirstButtonReturn: return
        case .alertSecondButtonReturn: throw Detour.throughThisMac
        default: throw Detour.backedOut
        }
    }

    /// Says why copying directly can't go ahead, and offers the other way.
    /// It never returns: the answer leaves as a `Detour`.
    private func offerThisMac(_ title: String, _ message: String) async throws -> Never {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Copy Through This Mac")
        alert.addButton(withTitle: "Cancel")
        throw await show(alert) == .alertFirstButtonReturn ? Detour.throughThisMac : Detour.backedOut
    }

    // MARK: - Changing things on the server

    /// Makes a folder in the open one and selects it.
    func makeFolder(named rawName: String) {
        guard let session, let location else { return }
        let typed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RemotePath.isSafeName(typed) else {
            notice = Notice(title: "That name can't be used.", message: "A name can't be empty or contain a slash.")
            return
        }
        let fileSystem = session.fileSystem
        guard let name = nameForServer(typed, on: fileSystem) else { return }
        let path = RemotePath.join(location.path, name)
        run(nil, failure: "The folder couldn't be made.") {
            if try await fileSystem.entry(at: path) != nil {
                throw CopyError.alreadyExists(name)
            }
            try await fileSystem.createDirectory(at: path)
            self.revealPath = path
            self.reload()
        }
    }

    func rename(_ entry: RemoteFileEntry, to rawName: String) {
        guard let session else { return }
        let typed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != entry.name, !typed.isEmpty else { return }
        guard RemotePath.isSafeName(typed) else {
            notice = Notice(title: "That name can't be used.", message: "A name can't contain a slash.")
            return
        }
        let fileSystem = session.fileSystem
        guard let name = nameForServer(typed, on: fileSystem) else { return }
        let newPath = RemotePath.join(RemotePath.parent(of: entry.path), name)
        run(nil, failure: "“\(entry.name)” couldn't be renamed.") {
            try await fileSystem.checkCanChange(entry)
            // Changing only the capitals is the same file on servers that
            // ignore case, so let the server decide that one.
            if name.lowercased() != entry.name.lowercased(), try await fileSystem.entry(at: newPath) != nil {
                throw CopyError.alreadyExists(name)
            }
            try await fileSystem.moveItem(at: entry.path, to: newPath)
            self.revealPath = newPath
            self.reload()
        }
    }

    /// Moves things in the open folder into `folder`, which is also on this server.
    func move(_ moving: [RemoteFileEntry], into folder: String) {
        guard let session, !moving.isEmpty else { return }
        let fileSystem = session.fileSystem
        run(moving.count == 1 ? "Moving “\(moving[0].name)”…" : "Moving \(moving.count) items…", failure: "Not everything could be moved.") {
            defer { self.reload() }
            for entry in moving {
                try Task.checkCancellation()
                // A folder can't go inside itself.
                if entry.isDirectory, RemotePath.isInside(folder, folder: entry.path) { continue }
                let newPath = RemotePath.join(folder, entry.name)
                guard newPath != entry.path else { continue }
                try await fileSystem.checkCanChange(entry)
                if try await fileSystem.entry(at: newPath) != nil {
                    throw CopyError.alreadyExists(entry.name)
                }
                try await fileSystem.moveItem(at: entry.path, to: newPath)
            }
        }
    }

    /// A typed name as this server keeps names, or nil, with the reason
    /// shown, when it can't hold that name.
    private func nameForServer(_ typed: String, on fileSystem: any RemoteFileSystem) -> String? {
        do {
            return try fileSystem.nameForNewItem(typed)
        } catch {
            notice = Notice(title: "That name can't be used.", message: FileErrorMessage.describe(error))
            return nil
        }
    }

    /// The text being typed in this window when a key was just pressed: a
    /// new name, or the filter. Keys such as ⌘⌫ belong to it, not the list.
    private var textBeingTyped: NSTextView? {
        guard NSApp.currentEvent?.type == .keyDown else { return nil }
        return window?.firstResponder as? NSTextView
    }

    /// Delete from the menu bar or ⌘⌫.
    func deleteFromMenu() {
        if let text = textBeingTyped {
            text.deleteToBeginningOfLine(nil)
        } else {
            deleteSelection()
        }
    }

    /// Enclosing Folder from the menu bar or ⌘↑.
    func goUpFromMenu() {
        if let text = textBeingTyped {
            text.moveToBeginningOfDocument(nil)
        } else {
            goUp()
        }
    }

    /// Asks, then deletes what's selected. Servers have no Trash.
    func deleteSelection() {
        guard let session, let location, !selection.isEmpty else { return }
        let doomed = selection
        let folder = location.path
        let connector = session.connector
        Task {
            let title: String
            if doomed.count == 1 {
                title = "Delete “\(doomed[0].name)”?"
            } else {
                title = "Delete \(doomed.count) items?"
            }
            let holdsFolders = doomed.contains { $0.isDirectory && !$0.isSymbolicLink }
            let message = "\(holdsFolders ? "Folders go with everything in them. " : "")"
                + "This deletes from \(session.machineName) straight away and can't be undone: servers have no Trash."
            guard await confirm(title: title, message: message, button: "Delete", isDestructive: true) else { return }

            run(doomed.count == 1 ? "Deleting “\(doomed[0].name)”…" : "Deleting \(doomed.count) items…", failure: "Not everything could be deleted.") {
                defer { self.reload() }
                // Its own connection, so a big folder doesn't hold up the window.
                let fileSystem = try await connector.open()
                do {
                    try await RemoteDelete.delete(doomed.map(\.name), in: folder, on: fileSystem)
                    await fileSystem.close()
                } catch {
                    await fileSystem.close()
                    throw error
                }
            }
        }
    }

    // MARK: - Favorites and the clipboard

    var isFavorite: Bool {
        guard let location else { return false }
        return app.favorites.favorite(machineID: location.machineID, placeID: location.placeID, path: location.path) != nil
    }

    func toggleFavorite() {
        guard let location, !location.path.isEmpty else { return }
        app.favorites.toggle(machineID: location.machineID, placeID: location.placeID, path: location.path, name: title)
        objectWillChange.send()
    }

    func copyPaths() {
        let paths = selection.isEmpty ? [location?.path].compactMap { $0 } : selection.map(\.path)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    // MARK: - Helpers

    /// Runs `work`, showing `title` at the bottom of the window while it does
    /// and `failure` with the reason if it fails. One at a time: a second
    /// waits for the first.
    private func run(_ title: String?, failure: String, _ work: @escaping () async throws -> Void) {
        let previous = workTask
        var task: Task<Void, Never>?
        task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            var shown: Activity?
            if let title {
                shown = Activity(title: title, cancel: { task?.cancel() })
                activity = shown
            }
            do {
                try await work()
            } catch is CancellationError {
                // Stopped on purpose.
            } catch {
                if !Task.isCancelled {
                    notice = Notice(title: failure, message: FileErrorMessage.describe(error))
                }
            }
            if let shown, activity?.id == shown.id { activity = nil }
        }
        workTask = task
    }

    private func transferEnded(_ job: TransferJob) {
        guard let session, let location, job.direction != .download,
              job.request.destination.key == session.connector.key,
              RemotePath.parent(of: job.request.destinationPath) == location.path else { return }
        // Several uploads or copies into one folder end close together: reload once.
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            reload()
        }
    }

    private func confirm(title: String, message: String, button: String, isDestructive: Bool = false) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = isDestructive ? .critical : .informational
        let action = alert.addButton(withTitle: button)
        action.hasDestructiveAction = isDestructive
        alert.addButton(withTitle: "Cancel")
        return await show(alert) == .alertFirstButtonReturn
    }

    private func show(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window {
            return await alert.beginSheetModal(for: window)
        }
        return alert.runModal()
    }

    private func present(_ panel: NSOpenPanel, then use: @escaping ([URL]) -> Void) {
        if let window {
            panel.beginSheetModal(for: window) { response in
                if response == .OK { use(panel.urls) }
            }
        } else if panel.runModal() == .OK {
            use(panel.urls)
        }
    }
}

/// The last step of a drag to Finder: moving the finished download from the
/// app's temporary space to where it was dropped.
nonisolated enum DragDelivery {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @concurrent
    static func move(_ staged: URL, to destination: URL) async throws {
        try FileManager.default.moveItem(at: staged, to: destination)
    }
}
