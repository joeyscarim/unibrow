import SwiftUI
import Combine

/// Long-press a file → Send to…: pick a machine with SSH, browse to a folder
/// over SFTP, and copy the file there. When the machine the file is on has SSH
/// too, it sends the file straight there (`DirectTransferScripts`); otherwise
/// the file goes through the phone.
struct SendToSheet: View {
    let item: SMBItem

    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore
    @EnvironmentObject private var machineStatus: MachineStatusStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var coordinator: SendToCoordinator
    @State private var path: [SendToRoute] = []

    init(item: SMBItem) {
        self.item = item
        _coordinator = StateObject(wrappedValue: SendToCoordinator(item: item))
    }

    var body: some View {
        Group {
            if case .transferring(let transfer) = coordinator.stage {
                NavigationStack {
                    TransferProgressView(transfer: transfer) { dismiss() }
                }
            } else {
                NavigationStack(path: $path) {
                    machineList
                        .navigationDestination(for: SendToRoute.self) { route in
                            RemoteFolderScreen(
                                session: coordinator.session(for: route.connection, pool: sshPool),
                                coordinator: coordinator,
                                folder: route.folder
                            )
                            .environmentObject(smbStore)
                            .environmentObject(machinesStore)
                            .environmentObject(sshPool)
                            .environmentObject(favoritesStore)
                        }
                }
                .overlay {
                    stageOverlay
                }
            }
        }
        .alert(
            "“\(coordinator.conflict?.name ?? item.name)” Already Exists",
            isPresented: Binding(
                get: { coordinator.conflict != nil },
                set: { if !$0 { coordinator.conflict = nil } }
            )
        ) {
            Button("Replace", role: .destructive) {
                coordinator.resolveConflict(.replace, smbStore: smbStore)
            }
            Button("Keep Both") {
                coordinator.resolveConflict(.keepBoth, smbStore: smbStore)
            }
            Button("Cancel", role: .cancel) {
                coordinator.conflict = nil
            }
        } message: {
            Text(item.isDirectory
                 ? "Something with this name is already in that folder. Replace deletes it and everything in it. Keep Both saves this one with a number added to its name."
                 : "A file with this name is already in that folder. Keep Both saves this one with a number added to its name.")
        }
        .onAppear {
            coordinator.configure(
                source: sourceMachineAndPlace,
                machinesStore: machinesStore,
                smbStore: smbStore,
                pool: sshPool
            )
        }
        .onDisappear {
            coordinator.close()
        }
    }

    /// Folders are only copied directly, by the machine they're on.
    private var canCopyFolder: Bool {
        sourceMachineAndPlace?.0.ssh != nil
    }

    /// Browsing a folder picked from the Files app, on this phone.
    private var isInFilesAppFolder: Bool {
        smbStore.activePlaceID.map(FilesAppFolder.isFilesAppPlace) ?? false
    }

    /// The machine and place the file is being browsed in.
    private var sourceMachineAndPlace: (Machine, MachinePlace)? {
        guard let placeID = smbStore.activePlaceID else { return nil }
        for machine in machinesStore.machines {
            if let place = machine.place(withID: placeID) { return (machine, place) }
        }
        return nil
    }

    /// Covers the folder browser while getting a direct transfer ready, or
    /// when it needs a decision.
    @ViewBuilder
    private var stageOverlay: some View {
        switch coordinator.stage {
        case .working(let message):
            NavigationStack {
                DirectWorkingView(message: message) {
                    coordinator.backToFolders()
                }
            }
            .hostKeyTrustAlert(challenge: coordinator.sourceSession?.pendingHostKey) { trusted in
                coordinator.sourceSession?.resolveHostKey(trusted: trusted)
            }
        case .problem(let problem):
            NavigationStack {
                DirectProblemView(
                    problem: problem,
                    setUp: { coordinator.setUpDirect() },
                    sendThroughPhone: { coordinator.sendThroughPhone() },
                    cancel: { coordinator.backToFolders() }
                )
            }
        case .choosing, .transferring:
            EmptyView()
        }
    }

    /// Every machine with SSH, including ones hidden from the Terminal tab.
    private var destinations: [SavedSSHConnection] {
        machinesStore.machines.compactMap(\.sshConnection)
    }

    private var machineList: some View {
        List {
            Section("Copying") {
                HStack(spacing: 12) {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .lineLimit(2)
                        if let size = item.size {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                if item.isDirectory, isInFilesAppFolder {
                    ContentUnavailableView(
                        "Can't Copy Folders Here",
                        systemImage: "folder.badge.questionmark",
                        description: Text("Folders are copied by the machine they're on, over SSH, so ones from the Files app can't be copied. Copy the files inside instead.")
                    )
                } else if item.isDirectory, !canCopyFolder {
                    ContentUnavailableView(
                        "Folders Need SSH Here",
                        systemImage: "folder.badge.questionmark",
                        description: Text("A folder is copied by the machine it's on, over SSH. Turn on SSH for \(sourceMachineAndPlace?.0.name ?? "this machine") in Settings → Machines to copy its folders.")
                    )
                } else if destinations.isEmpty {
                    ContentUnavailableView(
                        "No Machines with SSH",
                        systemImage: "apple.terminal",
                        description: Text("Turn on SSH for a machine in Settings → Machines to copy files to it.")
                    )
                } else {
                    ForEach(destinations) { connection in
                        let machine = machinesStore.machine(withID: connection.id)
                        // With several addresses, the one it answers at.
                        let host = machine.map(machineStatus.address(of:)) ?? connection.host
                        NavigationLink(value: SendToRoute(connection: connection, folder: nil)) {
                            MachineRowLabel(
                                icon: connection.displayIcon,
                                name: connection.name,
                                address: machine?.displayAddress(at: host) ?? connection.displayAddress
                            ) {
                                ConnectionLocationBadge(host: host, setting: connection.location ?? .automatic)
                                if let machine {
                                    MachineServiceStatus(machine: machine, service: .ssh, title: "SFTP")
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Copy To")
            } footer: {
                if item.isDirectory, canCopyFolder, let source = sourceMachineAndPlace?.0 {
                    Text("\(source.name) copies the folder and everything in it straight to the machine you pick, over SSH, and it keeps going if you close the app. The original stays where it is.")
                } else if item.isDirectory {
                    EmptyView()
                } else if let source = sourceMachineAndPlace?.0, source.ssh != nil {
                    Text("\(source.name) copies the file straight to the machine you pick, over SSH, and it keeps going if you close the app. If it can't, the copy goes through this phone instead. The original stays where it is.")
                } else {
                    Text("Files are copied over SFTP using the machine's SSH login. They pass through this phone, so keep the app open until the copy finishes. The original stays where it is.")
                }
            }
        }
        .navigationTitle("Copy To")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(role: .cancel) { dismiss() }
            }
        }
    }
}

struct SendToRoute: Hashable {
    let connection: SavedSSHConnection
    /// nil = the connection's home folder.
    let folder: String?
}

// MARK: - Coordinator

@MainActor
final class SendToCoordinator: ObservableObject {
    enum ConflictChoice { case replace, keepBoth }

    struct Conflict {
        let name: String
        let folder: String
        let session: SFTPSession
    }

    enum Stage {
        /// Picking a machine and folder.
        case choosing
        /// Getting a direct transfer ready, e.g. "Checking Macbook…".
        case working(String)
        /// A direct transfer can't start without a decision.
        case problem(DirectProblem)
        case transferring(FileTransfer)
    }

    struct DirectProblem {
        let title: String
        let message: String
        /// Offer to let the source machine sign in to the destination.
        var offersSetUp = false
        /// Offer to copy through the phone instead (files only).
        var offersPhone = true
    }

    /// What "Send Here" was pressed for, kept while a direct transfer gets ready.
    private struct PendingSend {
        let name: String
        let folder: String
        /// SFTP on the destination.
        let session: SFTPSession
        let replace: Bool
    }

    /// The machine the file is on, if it has SSH and could send it itself.
    private struct DirectSource {
        let machine: Machine
        let connection: SavedSSHConnection
        let place: MachinePlace
    }

    let item: SMBItem
    @Published private(set) var stage: Stage = .choosing
    @Published var conflict: Conflict?

    /// One SFTP connection at a time; opening another machine closes the last.
    private var session: SFTPSession?
    /// SSH on the machine the file is on, for a direct transfer.
    private(set) var sourceSession: SFTPSession?
    private var sourceObserver: AnyCancellable?

    private var directSource: DirectSource?
    private weak var machinesStore: MachinesStore?
    private weak var smbStore: SMBStore?
    private var pool: SSHConnectionPool?
    private var pending: PendingSend?
    /// The file's path on the source machine, once found.
    private var sourcePath: String?
    private var directTask: Task<Void, Never>?

    init(item: SMBItem) {
        self.item = item
    }

    func configure(
        source: (Machine, MachinePlace)?,
        machinesStore: MachinesStore,
        smbStore: SMBStore,
        pool: SSHConnectionPool
    ) {
        self.machinesStore = machinesStore
        self.smbStore = smbStore
        self.pool = pool
        if let (machine, place) = source, let connection = machine.sshConnection {
            directSource = DirectSource(machine: machine, connection: connection, place: place)
        }
    }

    func session(for connection: SavedSSHConnection, pool: SSHConnectionPool) -> SFTPSession {
        if let session, session.connection.id == connection.id {
            return session
        }
        session?.disconnect()
        let newSession = SFTPSession(connection: connection, pool: pool, purpose: .sendTo)
        session = newSession
        return newSession
    }

    func send(to folder: String, via session: SFTPSession, smbStore: SMBStore) async {
        let destination = SFTPSession.join(folder, item.name)
        if await session.exists(destination) {
            conflict = Conflict(name: item.name, folder: folder, session: session)
        } else {
            start(PendingSend(name: item.name, folder: folder, session: session, replace: false))
        }
    }

    func resolveConflict(_ choice: ConflictChoice, smbStore: SMBStore) {
        guard let conflict else { return }
        self.conflict = nil

        switch choice {
        case .replace:
            start(PendingSend(name: conflict.name, folder: conflict.folder, session: conflict.session, replace: true))
        case .keepBoth:
            Task {
                let name = await conflict.session.availableName(for: conflict.name, in: conflict.folder, isFolder: item.isDirectory)
                start(PendingSend(name: name, folder: conflict.folder, session: conflict.session, replace: false))
            }
        }
    }

    func close() {
        directTask?.cancel()
        directTask = nil
        if case .transferring(let transfer) = stage {
            // A direct transfer carries on without the phone.
            transfer.stopWatching()
        }
        session?.disconnect()
        session = nil
        sourceSession?.disconnect()
        sourceSession = nil
        sourceObserver = nil
    }

    /// Sends directly when the source machine can, otherwise through the phone.
    private func start(_ pending: PendingSend) {
        self.pending = pending
        if item.isDirectory {
            // Folders only go directly; the sheet doesn't offer them otherwise.
            guard let source = directSource else {
                stage = .problem(problem(
                    title: "Folders Need SSH Here",
                    message: "A folder is copied by the machine it's on, over SSH. Turn SSH on for it in Settings → Machines."
                ))
                return
            }
            stage = .working("Checking \(source.machine.name)…")
            directTask = Task { await prepareDirect(pending, from: source) }
            return
        }
        // The destination only checks the size when it's known; without that
        // check, a dropped connection could leave a short file.
        guard let source = directSource, item.size != nil else {
            startThroughPhone(pending)
            return
        }
        stage = .working("Checking \(source.machine.name)…")
        directTask = Task { await prepareDirect(pending, from: source) }
    }

    private func startThroughPhone(_ pending: PendingSend) {
        guard let sftp = pending.session.sftp, let smbStore else { return }

        let transfer = FileTransfer(
            fileName: pending.name,
            totalBytes: item.size ?? 0,
            destinationDescription: destinationDescription(pending)
        )
        stage = .transferring(transfer)

        let item = item
        transfer.start(
            read: { range in try await smbStore.readFile(item, range: range) },
            sftp: sftp,
            destinationPath: SFTPSession.join(pending.folder, pending.name),
            replaceExisting: pending.replace
        )
    }

    private func destinationDescription(_ pending: PendingSend) -> String {
        "\(pending.session.connection.name) · \(Self.displayPath(pending.folder, home: pending.session.homePath))"
    }

    // MARK: Direct transfers

    /// From a problem screen: send through the phone after all.
    func sendThroughPhone() {
        guard let pending else { return }
        startThroughPhone(pending)
    }

    /// From a problem screen or while checking: back to the folder.
    func backToFolders() {
        directTask?.cancel()
        directTask = nil
        pending = nil
        stage = .choosing
    }

    /// Lets the source machine sign in to the destination with a key of its
    /// own, then sends.
    func setUpDirect() {
        guard let pending, let source = directSource, let sourcePath else { return }
        let sourceName = source.machine.name
        let destinationName = pending.session.connection.name
        stage = .working("Letting \(sourceName) sign in to \(destinationName)…")

        directTask = Task {
            do {
                let shell = try await connectSource(source, pending: pending)
                let made = DirectTransferScripts.fields(
                    try await shell.run(DirectTransferScripts.makeKey(comment: DirectTransferScripts.keyComment(sourceName: sourceName)))
                )
                guard let key = made["key"]?.first, DirectTransferScripts.isPlausiblePublicKey(key) else {
                    throw DirectTransferError("Couldn't make a key on \(sourceName).")
                }
                let added = DirectTransferScripts.fields(
                    try await pending.session.run(DirectTransferScripts.authorize(publicKey: key))
                )
                guard added["result"] != nil else {
                    throw DirectTransferError("Couldn't add \(sourceName)'s key on \(destinationName).")
                }
                try await checkAndLaunch(pending, from: source, shell: shell, path: sourcePath, afterSetUp: true)
            } catch {
                guard !Task.isCancelled else { return }
                stage = .problem(problem(
                    title: "Couldn't Set Up Direct Copying",
                    message: SSHSession.describe(error) + phoneHint
                ))
            }
        }
    }

    /// " You can copy it through this phone instead.", for files.
    private var phoneHint: String {
        item.isDirectory ? "" : " You can copy it through this phone instead."
    }

    /// A problem that offers the phone only for files.
    private func problem(title: String, message: String, offersSetUp: Bool = false) -> DirectProblem {
        DirectProblem(title: title, message: message, offersSetUp: offersSetUp, offersPhone: !item.isDirectory)
    }

    private func prepareDirect(_ pending: PendingSend, from source: DirectSource) async {
        let name = source.machine.name
        do {
            let shell = try await connectSource(source, pending: pending)
            guard let path = try await path(on: source, shell: shell) else {
                let shareName: String
                if case .share(let share) = source.place { shareName = share.displayName } else { shareName = "the share" }
                stage = .problem(problem(
                    title: "Where Is “\(shareName)” on \(name)?",
                    message: "To copy directly, Unibrow needs the folder the share is in on \(name). Add it under the share in Machines → \(name)."
                        + (item.isDirectory ? "" : " Or copy it through this phone.")
                ))
                return
            }
            sourcePath = path
            try await checkAndLaunch(pending, from: source, shell: shell, path: path, afterSetUp: false)
        } catch {
            guard !Task.isCancelled else { return }
            stage = .problem(problem(
                title: "Couldn't Reach \(name)",
                message: SSHSession.describe(error) + phoneHint
            ))
        }
    }

    /// SSH on the source machine: the destination's session when it's the same
    /// machine, otherwise its own (on the shared connection).
    private func connectSource(_ source: DirectSource, pending: PendingSend) async throws -> SFTPSession {
        if source.machine.id == pending.session.connection.id {
            return pending.session
        }

        let shell: SFTPSession
        if let sourceSession, sourceSession.connection.id == source.connection.id {
            shell = sourceSession
        } else {
            guard let pool else { throw DirectTransferError("Not ready yet.") }
            sourceSession?.disconnect()
            shell = SFTPSession(connection: source.connection, pool: pool, purpose: .sendTo)
            sourceSession = shell
            // Republish so the host-key prompt shows.
            sourceObserver = shell.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }

        if shell.state != .connected {
            shell.connect(password: machinesStore?.password(forMachineID: source.machine.id, kind: .ssh) ?? "")
        }
        for await state in shell.$state.values {
            switch state {
            case .connected: return shell
            case .failed(let message): throw DirectTransferError(message)
            case .idle, .connecting: continue
            }
        }
        throw CancellationError()
    }

    /// The file's path on the source machine. For a share, that's the share's
    /// folder there plus the path inside the share; if the folder isn't set,
    /// asks the machine and remembers the answer.
    private func path(on source: DirectSource, shell: SFTPSession) async throws -> String? {
        switch source.place {
        case .sftp:
            return item.path
        case .share(let share):
            if let folder = share.localPath?.trimmingCharacters(in: .whitespaces), !folder.isEmpty {
                return DirectTransferScripts.pathOnMachine(shareFolder: folder, pathInShare: item.path)
            }
            let output = try await shell.run(DirectTransferScripts.findShare(named: share.name))
            guard let folder = DirectTransferScripts.sharePath(named: share.name, in: output) else { return nil }
            remember(folder, for: share, on: source.machine.id)
            return DirectTransferScripts.pathOnMachine(shareFolder: folder, pathInShare: item.path)
        }
    }

    private func remember(_ folder: String, for share: SMBShare, on machineID: UUID) {
        guard var machine = machinesStore?.machine(withID: machineID),
              let index = machine.smb?.shares.firstIndex(where: { $0.id == share.id }) else { return }
        machine.smb?.shares[index].localPath = folder
        machinesStore?.update(machine)
    }

    private func checkAndLaunch(
        _ pending: PendingSend,
        from source: DirectSource,
        shell: SFTPSession,
        path: String,
        afterSetUp: Bool
    ) async throws {
        let sourceName = source.machine.name
        let destinationName = pending.session.connection.name
        var destination = Self.destination(pending, from: source)

        let result = DirectTransferScripts.fields(
            try await shell.run(DirectTransferScripts.check(
                sourcePath: path,
                destination: destination,
                isFolder: item.isDirectory,
                destinationFolder: pending.folder
            ))
        )
        try Task.checkCancellation()

        let isMac = result["os"]?.first == "Darwin"
        guard result["source"]?.first == "ok" else {
            stage = .problem(problem(
                title: "Couldn't Find \(item.isDirectory ? "the Folder" : "the File") on \(sourceName)",
                message: "Looked for it at \(path). If that's the wrong folder for the share, change it in Machines → \(sourceName)."
                    + (item.isDirectory ? "" : " Or copy it through this phone.")
                    + (isMac ? "\n\n" + Self.macDiskAccessHint : "")
            ))
            return
        }

        // With several addresses, the one the source signed in at.
        if let host = result["host"]?.first, destination?.candidateHosts.contains(host) == true {
            destination?.host = host
        }

        switch result["login"]?.first {
        case "ok":
            if result["inside"]?.first == "yes" {
                stage = .problem(problem(
                    title: "Can't Copy a Folder into Itself",
                    message: "That folder is inside “\(item.name)”. Pick a folder somewhere else."
                ))
                return
            }
            if item.isDirectory, result["tar"]?.first == "missing" {
                stage = .problem(problem(
                    title: "\(sourceName) Can't Pack Up Folders",
                    message: "The tar command isn't installed on \(sourceName), so it can't copy folders."
                ))
                return
            }
            let folderBytes = result["bytes"]?.first.flatMap { Int64($0) }
            // A link to a folder is sent as the folder it points at.
            let path = result["real"]?.first ?? path
            try await launch(pending, from: source, shell: shell, path: path, destination: destination, isMac: isMac, folderBytes: folderBytes)
        case "nossh":
            stage = .problem(problem(
                title: "\(sourceName) Doesn't Have SSH",
                message: "The ssh command isn't installed on \(sourceName), so it can't copy files itself." + phoneHint
            ))
        default:
            let details = (result["detail"] ?? []).filter { !$0.isEmpty }
            // Each address's own line when there are several, else the last.
            let detail = (destination?.candidateHosts.count ?? 0) > 1
                ? details.joined(separator: "\n")
                : details.last ?? ""
            if !afterSetUp, details.contains(where: { $0.localizedCaseInsensitiveContains("permission denied") }) {
                stage = .problem(problem(
                    title: "Copy Directly from \(sourceName)?",
                    message: "\(sourceName) can copy this straight to \(destinationName): faster, and it keeps going if you close the app. First it needs to be able to sign in there.\n\nSet Up makes a key on \(sourceName) (~/.ssh/unibrow_transfers_ed25519) and adds it to ~/.ssh/authorized_keys on \(destinationName). Remove that line to undo it.",
                    offersSetUp: true
                ))
            } else {
                stage = .problem(problem(
                    title: afterSetUp ? "\(sourceName) Still Can't Sign In" : "\(sourceName) Can't Reach \(destinationName)",
                    message: (detail.isEmpty ? "" : "\(detail)\n\n")
                        + "\(sourceName) connects to \(destinationName) at \(destination?.candidateHosts.joined(separator: ", then ") ?? "?")." + phoneHint
                ))
            }
        }
    }

    /// macOS keeps SSH out of Documents, Desktop, Downloads and external drives
    /// unless Remote Login is given full disk access.
    static let macDiskAccessHint = "On a Mac, SSH can only read some folders (like Documents, Desktop and external drives) with System Settings → General → Sharing → Remote Login → ⓘ → Allow full disk access for remote users turned on."

    /// How the source machine reaches the destination, or nil for the same machine.
    private static func destination(_ pending: PendingSend, from source: DirectSource) -> DirectTransferScripts.Destination? {
        let connection = pending.session.connection
        guard connection.id != source.machine.id else { return nil }
        return DirectTransferScripts.Destination(
            username: connection.username,
            host: connection.host,
            port: connection.port,
            hosts: connection.candidateHosts
        )
    }

    private func launch(
        _ pending: PendingSend,
        from source: DirectSource,
        shell: SFTPSession,
        path: String,
        destination: DirectTransferScripts.Destination?,
        isMac: Bool,
        folderBytes: Int64?
    ) async throws {
        let isFolder = item.isDirectory
        guard DirectTransferScripts.isSafeName(pending.name) else {
            throw DirectTransferError("“\(pending.name)” can't be used as a name there.")
        }
        guard !isFolder || folderBytes != nil else {
            throw DirectTransferError("Couldn't work out the folder's size on \(source.machine.name).")
        }
        let totalBytes = isFolder ? folderBytes ?? 0 : item.size ?? 0

        let jobID = UUID().uuidString
        let started = try await shell.run(DirectTransferScripts.start(
            jobID: jobID,
            sourcePath: path,
            destination: destination,
            destinationFolder: pending.folder,
            name: pending.name,
            expectedSize: totalBytes,
            isFolder: isFolder,
            replace: pending.replace
        ))
        try Task.checkCancellation()
        guard started.contains("started") else {
            throw DirectTransferError("Couldn't start the transfer on \(source.machine.name).")
        }

        let transfer = FileTransfer(
            fileName: pending.name,
            totalBytes: totalBytes,
            destinationDescription: destinationDescription(pending),
            route: .direct(from: source.machine.name)
        )
        let receiver = pending.session
        let partial = DirectTransferScripts.partialPath(folder: pending.folder, name: pending.name)

        transfer.watch(FileTransfer.DirectJob(
            poll: {
                let result = DirectTransferScripts.fields(try await shell.run(DirectTransferScripts.poll(jobID: jobID)))
                if result["running"] != nil { return .running }
                var message = result["log"]?.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if result["exit"]?.first == "0" { return .finished }
                if let code = result["exit"]?.first {
                    message = message ?? "The copy stopped with error \(code)."
                }
                if isMac, message?.contains("Operation not permitted") == true {
                    message! += "\n\n" + Self.macDiskAccessHint
                }
                return .failed(message ?? "The copy stopped before it finished.")
            },
            progress: {
                guard isFolder else { return await receiver.fileSize(partial) }
                let output = try? await receiver.run(DirectTransferScripts.partialFolderSize(partialPath: partial))
                return output.flatMap { DirectTransferScripts.fields($0)["bytes"]?.first }.flatMap { Int64($0) }
            },
            cancel: {
                _ = try? await shell.run(DirectTransferScripts.cancel(jobID: jobID))
                // The destination removes its partial file when the copy is cut
                // off; this catches the case where it couldn't.
                try? await Task.sleep(for: .seconds(1))
                if isFolder {
                    _ = try? await receiver.run(DirectTransferScripts.removePartialFolder(partialPath: partial))
                } else {
                    await receiver.removeIfPresent(partial)
                }
                _ = try? await shell.run(DirectTransferScripts.cleanUp(jobID: jobID))
            },
            cleanUp: {
                _ = try? await shell.run(DirectTransferScripts.cleanUp(jobID: jobID))
            }
        ))
        stage = .transferring(transfer)
    }

    /// Shows the home folder as "~", e.g. "~/Downloads".
    static func displayPath(_ path: String, home: String) -> String {
        guard home != "/", path.hasPrefix(home) else { return path }
        return "~" + path.dropFirst(home.count)
    }
}

// MARK: - Folder browser

private struct RemoteFolderScreen: View {
    @ObservedObject var session: SFTPSession
    let coordinator: SendToCoordinator
    let folder: String?

    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var favoritesStore: FavoriteFoldersStore

    @State private var entries: [RemoteFileEntry]?
    @State private var loadError: String?
    @State private var isSending = false
    @State private var showingNewFolder = false
    @State private var newFolderName = ""

    private var currentFolder: String { folder ?? session.homePath }

    var body: some View {
        content
            .navigationTitle(folder.map { ($0 as NSString).lastPathComponent } ?? session.connection.name)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if session.state == .connected {
                    sendBar
                }
            }
            .toolbar {
                if session.state == .connected {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            newFolderName = ""
                            showingNewFolder = true
                        } label: {
                            Image(systemName: "folder.badge.plus")
                        }
                        .accessibilityLabel("New Folder")
                    }
                }
            }
            .task(id: session.state) {
                switch session.state {
                case .idle:
                    session.connect(password: machinesStore.password(forMachineID: session.connection.id, kind: .ssh))
                case .connected:
                    await load()
                default:
                    break
                }
            }
            .hostKeyTrustAlert(challenge: session.pendingHostKey) { trusted in
                session.resolveHostKey(trusted: trusted)
            }
            .alert("New Folder", isPresented: $showingNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") { Task { await createFolder() } }
                Button("Cancel", role: .cancel) { }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch session.state {
        case .idle, .connecting:
            ProgressView()
                .accessibilityLabel("Connecting")

        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Connect", systemImage: "exclamationmark.triangle")
            } description: {
                ErrorMessageText(message)
            } actions: {
                Button("Try Again") {
                    session.connect(password: machinesStore.password(forMachineID: session.connection.id, kind: .ssh))
                }
            }

        case .connected:
            if let loadError {
                ContentUnavailableView {
                    Label("Couldn't Open Folder", systemImage: "folder.badge.questionmark")
                } description: {
                    ErrorMessageText(loadError)
                }
            } else if let entries {
                List {
                    // At the machine's top level: its favorite folders, to jump straight there.
                    if folder == nil, !favoriteFolders.isEmpty {
                        Section("Favorites") {
                            ForEach(favoriteFolders, id: \.path) { favorite in
                                NavigationLink(value: SendToRoute(connection: session.connection, folder: favorite.path)) {
                                    Label {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(favorite.name)
                                            Text(SendToCoordinator.displayPath(favorite.path, home: session.homePath))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    } icon: {
                                        Image(systemName: "star.fill")
                                    }
                                }
                            }
                        }
                    }

                    Section {
                        if entries.isEmpty {
                            Text("This folder is empty.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(entries) { entry in
                            if entry.isDirectory {
                                NavigationLink(value: SendToRoute(connection: session.connection, folder: entry.path)) {
                                    Label(entry.name, systemImage: "folder.fill")
                                }
                            } else {
                                Label(entry.name, systemImage: "doc")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text(SendToCoordinator.displayPath(currentFolder, home: session.homePath))
                            .textCase(nil)
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    /// This machine's favorite folders as paths on the machine. Over SFTP
    /// that's the path itself; in a share, the share's folder on the machine
    /// plus the path inside it, when that folder is known (set in the share's
    /// settings, or found by an earlier direct copy).
    private var favoriteFolders: [(name: String, path: String)] {
        guard let machine = machinesStore.machine(withID: session.connection.id) else { return [] }
        var seen = Set<String>()
        return favoritesStore.favorites.compactMap { favorite -> (name: String, path: String)? in
            guard favorite.machineID == machine.id, let place = machine.place(withID: favorite.placeID) else { return nil }
            let path: String
            switch place {
            case .sftp:
                path = favorite.path
            case .share(let share):
                guard let folder = share.localPath?.trimmingCharacters(in: .whitespaces), !folder.isEmpty else { return nil }
                path = DirectTransferScripts.pathOnMachine(shareFolder: folder, pathInShare: favorite.path)
            }
            guard seen.insert(path).inserted else { return nil }
            return (favorite.name, path)
        }
    }

    private var sendBar: some View {
        Button {
            isSending = true
            Task {
                await coordinator.send(to: currentFolder, via: session, smbStore: smbStore)
                isSending = false
            }
        } label: {
            Label("Copy Here", systemImage: "doc.on.doc.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .disabled(isSending)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func load() async {
        do {
            entries = try await session.list(currentFolder, hidingHiddenFiles: smbStore.hideHiddenFiles)
            loadError = nil
        } catch {
            loadError = SSHSession.describe(error)
        }
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return }
        do {
            try await session.makeDirectory(SFTPSession.join(currentFolder, name))
            await load()
        } catch {
            loadError = SSHSession.describe(error)
        }
    }
}

// MARK: - Progress

private struct TransferProgressView: View {
    @ObservedObject var transfer: FileTransfer
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            statusIcon
                .font(.system(size: 52))
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))

            VStack(spacing: 6) {
                Text(transfer.fileName)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("to \(transfer.destinationDescription)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Label(routeDescription, systemImage: transfer.isDirect ? "arrow.left.arrow.right" : "iphone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }

            if transfer.phase == .running || transfer.phase == .finished {
                ProgressView(value: transfer.fractionComplete)
                    .padding(.horizontal, 24)
            }

            Text(statusText)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Spacer()

            VStack(spacing: 10) {
                // A direct transfer doesn't need the phone, so it can be closed.
                if transfer.isDirect, transfer.phase == .running {
                    Button {
                        onDone()
                    } label: {
                        Text("Close")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                }

                Button(role: transfer.phase == .running && transfer.isDirect ? .destructive : nil) {
                    if transfer.phase == .running {
                        transfer.cancel()
                    } else {
                        onDone()
                    }
                } label: {
                    Text(transfer.phase == .running ? (transfer.isDirect ? "Cancel Transfer" : "Cancel") : "Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glass)
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(transfer.phase == .running && !transfer.isDirect)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = !transfer.isDirect }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var routeDescription: String {
        switch transfer.route {
        case .throughPhone: "Through this phone"
        case .direct(let source): "Directly from \(source)"
        }
    }

    private var title: String {
        switch transfer.phase {
        case .running: "Copying…"
        case .finished: "Copied"
        case .failed: "Couldn't Copy"
        case .cancelled: "Cancelled"
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch transfer.phase {
        case .running:
            Image(systemName: "doc.on.doc.fill").foregroundStyle(.tint)
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .cancelled:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        let sent = ByteCountFormatter.string(fromByteCount: transfer.sentBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: transfer.totalBytes, countStyle: .file)

        switch transfer.phase {
        case .running:
            var text = "\(sent) of \(total)"
            if transfer.bytesPerSecond > 0 {
                let speed = ByteCountFormatter.string(fromByteCount: Int64(transfer.bytesPerSecond), countStyle: .file)
                text += " · \(speed)/s"
                let remaining = Double(transfer.totalBytes - transfer.sentBytes) / transfer.bytesPerSecond
                if remaining.isFinite, remaining > 1 {
                    let formatter = DateComponentsFormatter()
                    formatter.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
                    formatter.unitsStyle = .abbreviated
                    if let left = formatter.string(from: remaining) { text += " · \(left) left" }
                }
            }
            if transfer.isDirect {
                text += "\nIt keeps going if you close this."
            }
            return text
        case .finished:
            return "\(total) copied."
        case .failed(let message):
            return message
        case .cancelled:
            return "Nothing was saved on the other computer."
        }
    }
}


// MARK: - Direct transfer screens

struct DirectTransferError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Shown while checking the source machine or setting up a key.
private struct DirectWorkingView: View {
    let message: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Copy To")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: cancel)
            }
        }
    }
}

/// A direct transfer that can't start yet: set it up, or send through the phone.
private struct DirectProblemView: View {
    let problem: SendToCoordinator.DirectProblem
    let setUp: () -> Void
    let sendThroughPhone: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: problem.offersSetUp ? "arrow.left.arrow.right.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 52))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(problem.offersSetUp ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))

            VStack(spacing: 8) {
                Text(problem.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(problem.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)

            Spacer()

            VStack(spacing: 10) {
                if problem.offersSetUp {
                    Button(action: setUp) {
                        Text("Set Up and Copy Directly")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                }

                if problem.offersPhone {
                    Button(action: sendThroughPhone) {
                        Text("Copy Through This Phone")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glass)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Copy To")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: cancel)
            }
        }
    }
}
