import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// How a window's file list is ordered. Folders always come first.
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

    struct Location: Hashable {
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
        let location: Location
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

    static let hiddenFilesKey = "mac_show_hidden_files"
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
        didSet { if sort != oldValue { applyFilterAndSort() } }
    }
    @Published var filter = "" {
        didSet { if filter != oldValue { applyFilterAndSort() } }
    }
    @Published var showsHiddenFiles: Bool {
        didSet {
            guard showsHiddenFiles != oldValue else { return }
            UserDefaults.standard.set(showsHiddenFiles, forKey: Self.hiddenFilesKey)
            applyFilterAndSort()
        }
    }

    @Published var hostKeyChallenge: SSHHostKeyChallenge?
    @Published var passwordRequest: PasswordRequest?
    @Published var notice: Notice?
    @Published private(set) var activity: Activity?
    @Published var isNamingNewFolder = false
    /// The machine form, when it's showing: for a new machine or an edit.
    @Published var machineForm: MachineFormRequest?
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

    @Published private var history: [Location] = []
    @Published private var historyIndex = -1

    /// The window, for sheets. Set by the window's view.
    weak var window: NSWindow?

    private(set) var session: PlaceSession?
    /// The sidebar row the window last selected by itself, so that change
    /// isn't taken for a click.
    private var syncedSidebarItem: SidebarItem?
    private var allEntries: [RemoteFileEntry] = []
    private var loadTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    private var observations: Set<AnyCancellable> = []

    init() {
        app = .shared
        showsHiddenFiles = UserDefaults.standard.bool(forKey: Self.hiddenFilesKey)
        app.browsers.add(self)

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

    /// The folder's name, for the window's title.
    var title: String {
        guard let location, let session else {
            return machine?.name ?? "Unibrow"
        }
        let name = RemotePath.name(of: location.path)
        if !name.isEmpty { return name }
        return session.isShare ? session.placeTitle : "/"
    }

    var subtitle: String {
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

    func open(_ item: SidebarItem) {
        // The window moved the selection itself, to show where it is.
        let wasSynced = item == syncedSidebarItem
        syncedSidebarItem = nil
        if wasSynced { return }

        switch item {
        case .place(let machineID, let placeID):
            go(to: Location(machineID: machineID, placeID: placeID, path: ""))
        case .favorite(let id):
            guard let favorite = app.favorites.favorites.first(where: { $0.id == id }) else { return }
            let path = "/" + FavoriteFolder.normalized(favorite.path)
            go(to: Location(machineID: favorite.machineID, placeID: favorite.placeID, path: path))
        }
    }

    func go(to target: Location, addToHistory: Bool = true) {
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
        go(to: location, addToHistory: false)
    }

    /// Tries the place in the sidebar again, after a failure.
    func retry() {
        if let location {
            go(to: location, addToHistory: false)
        } else if let sidebarSelection {
            open(sidebarSelection)
        }
    }

    /// Closes the connection, when the window closes.
    func shutDown() {
        loadTask?.cancel()
        workTask?.cancel()
        reloadTask?.cancel()
        resolveHostKey(trusted: false)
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
            allEntries = listed.compactMap { entry in
                RemotePath.isSafeName(entry.name) ? entry.moved(to: RemotePath.join(path, entry.name)) : nil
            }
            if location != resolved {
                location = resolved
                selection = []
                if !filter.isEmpty { filter = "" }
            }
            applyFilterAndSort()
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
        // A favorite stays selected only while the window is in its folder.
        if case .favorite(let id) = sidebarSelection,
           let favorite = app.favorites.favorites.first(where: { $0.id == id }),
           favorite.matches(machineID: place.machineID, placeID: place.placeID, path: place.path) {
            return
        }
        let item = SidebarItem.place(machineID: place.machineID, placeID: place.placeID)
        if sidebarSelection != item {
            syncedSidebarItem = item
            sidebarSelection = item
        }
    }

    private func closeSession() {
        guard let old = session else { return }
        session = nil
        Task { await old.fileSystem.close() }
    }

    private func machinesChanged(_ machines: [Machine]) {
        guard let location, app.demo == nil else { return }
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
            sidebarSelection = nil
            phase = .empty
        }
    }

    private func applyFilterAndSort() {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        let shown = allEntries.filter { entry in
            if !showsHiddenFiles, entry.isHidden || entry.name.hasPrefix(".") { return false }
            return needle.isEmpty || entry.name.localizedCaseInsensitiveContains(needle)
        }
        entries = sort.sorted(shown)
        // Keep what's still there selected.
        let paths = Set(entries.map(\.path))
        let kept = selection.filter { paths.contains($0.path) }
        if kept.count != selection.count { selection = kept }
    }

    // MARK: - Passwords and server keys

    func submitPassword(_ password: String, remember: Bool, for request: PasswordRequest) {
        app.setPassword(password, for: request.machine, kind: request.kind, remember: remember)
        passwordRequest = nil
        go(to: request.location)
    }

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

    /// Queues an upload of each file or folder into `folder`, asking what to
    /// do about names that are already there.
    func upload(_ urls: [URL], into folder: String) {
        guard let session, !urls.isEmpty else { return }
        let connector = session.connector
        let fileSystem = session.fileSystem
        Task {
            let listed: [RemoteFileEntry]
            do {
                listed = try await fileSystem.contentsOfDirectory(at: folder)
            } catch {
                notice = Notice(title: "Couldn't upload to “\(RemotePath.name(of: folder))”.", message: FileErrorMessage.describe(error))
                return
            }
            // Servers differ on whether "A.txt" and "a.txt" are one file, so
            // either way of telling counts as taken.
            var taken = Set(listed.map { $0.name.lowercased() })
            for job in app.queue.jobs where !job.state.isOver && job.request.destination.key == connector.key
                && RemotePath.parent(of: job.request.destinationPath) == folder {
                taken.insert(job.name.lowercased())
            }

            var forAll: ConflictChoice?
            for (index, url) in urls.enumerated() {
                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                // Written the way the server keeps names. One it can't hold
                // at all goes on as it is, and the transfer says why it failed.
                var name = (try? fileSystem.nameForNewItem(url.lastPathComponent)) ?? url.lastPathComponent
                var replace = false

                if taken.contains(name.lowercased()) {
                    let choice: ConflictChoice
                    if let forAll {
                        choice = forAll
                    } else {
                        let answer = await askAboutConflict(name: name, isFolder: isFolder, othersLeft: urls.count - index - 1)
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
                        name = await FileNames.available(for: name, isFolder: isFolder) { taken.contains($0.lowercased()) }
                    }
                }
                taken.insert(name.lowercased())

                let job = TransferJob(
                    request: .init(
                        source: .localFolder(url.deletingLastPathComponent(), name: "This Mac"),
                        sourcePath: "/" + url.lastPathComponent,
                        destination: connector,
                        destinationPath: RemotePath.join(folder, name),
                        replaceExisting: replace
                    ),
                    direction: .upload
                )
                app.queue.add(job)
            }
        }
    }

    private func askAboutConflict(name: String, isFolder: Bool, othersLeft: Int) async -> (choice: ConflictChoice, forAll: Bool) {
        let alert = NSAlert()
        alert.messageText = "“\(name)” is already in this folder."
        alert.informativeText = isFolder
            ? "Merging adds what's in your folder to the one on the server. Files with the same name are replaced, which can't be undone."
            : "Replacing it can't be undone."
        alert.addButton(withTitle: isFolder ? "Merge" : "Replace")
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
        guard let session, let location, job.direction == .upload,
              job.request.destination.key == session.connector.key,
              RemotePath.parent(of: job.request.destinationPath) == location.path else { return }
        // Several uploads into one folder end close together: reload once.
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
