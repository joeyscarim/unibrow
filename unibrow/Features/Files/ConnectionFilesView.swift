import Combine
import SwiftUI

/// One place opened in Files: a machine's share over SMB, its SSH home folder
/// over SFTP, or a folder picked from the Files app. Connects, then shows the
/// top folder.
struct ConnectionFilesView: View {
    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @EnvironmentObject private var filesAppFolders: FilesAppFoldersStore
    @Environment(\.filesNavigateToDepth) private var navigateToDepth
    @Environment(\.filesOpenFolders) private var openFolders
    let source: Source
    /// A folder to open once connected (a favorite), with the folders above it.
    var openPath: String? = nil

    enum Source {
        case machine(Machine, MachinePlace)
        case filesApp(FilesAppFolder)
    }

    init(machine: Machine, place: MachinePlace, openPath: String? = nil) {
        self.init(source: .machine(machine, place), openPath: openPath)
    }

    init(source: Source, openPath: String? = nil) {
        self.source = source
        self.openPath = openPath
    }

    @State private var showGrid = true
    @State private var phase: ConnectionPhase = .connecting
    /// Where this place starts, kept from when it connected. Read live from the
    /// store it would jump back to "/" on disconnect, while this screen is still
    /// on its way out, and try to load a folder on a closed connection.
    @State private var rootPath = "/"
    /// While connecting over SFTP, so a new host key can be shown for approval.
    @State private var connectingSession: SFTPSession?
    /// Whether `openPath` has been opened, so coming back up doesn't reopen it.
    @State private var openedPath = false

    private enum ConnectionPhase: Equatable {
        case connecting
        case connected
        case failed(String)
    }

    private var placeID: String {
        switch source {
        case .machine(let machine, let place): machine.placeID(of: place)
        case .filesApp(let folder): folder.placeID
        }
    }

    /// The machine's name when it's the only place, else the place's.
    private var title: String {
        switch source {
        case .machine(let machine, let place): machine.places.count > 1 ? place.title : machine.name
        case .filesApp(let folder): folder.name
        }
    }

    var body: some View {
        Group {
            switch phase {
            case .connecting:
                ProgressView()
                    .accessibilityLabel("Connecting")

            case .connected:
                SMBDirectoryView(
                    path: rootPath,
                    title: title,
                    showGrid: $showGrid
                )
                .onAppear(perform: openFavoriteIfNeeded)

            case .failed(let message):
                ContentUnavailableView {
                    if case .filesApp = source {
                        Label("Can't Open Folder", systemImage: "questionmark.folder")
                    } else {
                        Label("Not Connected", systemImage: "externaldrive.badge.questionmark")
                    }
                } description: {
                    ErrorMessageText(message)
                } actions: {
                    Button("Try Again") {
                        Task { await connect() }
                    }
                }
            }
        }
        // Registered outside the `connected` branch: declared inside it, the
        // destination didn't exist yet when a favorite pushed its folders on
        // connecting, and the push showed a warning screen instead.
        .navigationDestination(for: SMBDirectoryDestination.self) { destination in
            SMBDirectoryView(
                path: destination.path,
                title: destination.title,
                showGrid: $showGrid
            )
            // Pushed folders don't always inherit this view's
            // environment, so hand the breadcrumb its values directly.
            .environment(\.filesRootTitle, title)
            .environment(\.filesRootPath, rootPath)
            .environment(\.filesNavigateToDepth, navigateToDepth)
        }
        .environment(\.filesRootTitle, title)
        .environment(\.filesRootPath, rootPath)
        .background {
            if let connectingSession {
                HostKeyPrompt(session: connectingSession)
            }
        }
        .task(id: placeID) {
            await connect()
        }
    }

    /// Pushes the folders from the top of the place down to `openPath`, so the
    /// breadcrumbs and Back work as if you'd tapped your way there.
    private func openFavoriteIfNeeded() {
        guard let openPath, !openedPath else { return }
        openedPath = true
        openFolders?(Self.folders(downTo: openPath, from: rootPath))
    }

    static func folders(downTo path: String, from root: String) -> [SMBDirectoryDestination] {
        let parts = path.split(separator: "/").map(String.init)
        let rootParts = root.split(separator: "/").map(String.init)
        guard parts.count > rootParts.count, parts.starts(with: rootParts) else {
            // Not below the place's top (its start folder changed): just that folder.
            guard !parts.isEmpty, parts != rootParts else { return [] }
            return [SMBDirectoryDestination(path: path, title: parts.last ?? path)]
        }
        let prefix = path.hasPrefix("/") ? "/" : ""
        return (rootParts.count..<parts.count).map { index in
            SMBDirectoryDestination(
                path: prefix + parts[...index].joined(separator: "/"),
                title: parts[index]
            )
        }
    }

    private func connect() async {
        if smbStore.isActive(placeID: placeID) {
            rootPath = smbStore.rootPath
            phase = .connected
            return
        }

        phase = .connecting

        do {
            switch source {
            case .machine(let machine, .share(let share)):
                guard let connection = machine.smbConnection(for: share) else { throw SMBStoreError.notConnected }
                try await smbStore.connect(
                    using: connection,
                    password: machinesStore.password(for: machine, kind: .smb)
                )
            case .machine(let machine, .sftp(let startFolder)):
                try await connectSFTP(machine: machine, startFolder: startFolder)
            case .filesApp(let folder):
                try await openFilesAppFolder(folder)
            }
            guard !Task.isCancelled else { return }
            rootPath = smbStore.rootPath
            phase = .connected
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// Opens the folder's bookmark, and lists it once so a folder that's gone
    /// or can't be read says so here.
    private func openFilesAppFolder(_ folder: FilesAppFolder) async throws {
        let fileSystem = LocalFileSystem(rootURL: try filesAppFolders.resolvedURL(for: folder))
        do {
            _ = try await fileSystem.contentsOfDirectory(at: "/")
        } catch {
            await fileSystem.close()
            throw FilesAppFolderError(folder: folder, underlying: error)
        }
        guard !Task.isCancelled else {
            await fileSystem.close()
            throw CancellationError()
        }
        await smbStore.attach(localFileSystem: fileSystem, placeID: folder.placeID, summary: folder.displayPath)
    }

    private func connectSFTP(machine: Machine, startFolder: String?) async throws {
        guard let connection = machine.sshConnection else { throw SMBStoreError.notConnected }
        let session = SFTPSession(connection: connection, pool: sshPool, purpose: .files)
        connectingSession = session
        defer { connectingSession = nil }

        session.connect(password: machinesStore.password(for: machine, kind: .ssh))
        for await state in session.$state.values {
            if state == .connected { break }
            if case .failed(let message) = state { throw SFTPPlaceError(message: message) }
        }

        guard !Task.isCancelled, session.state == .connected else {
            session.disconnect()
            throw CancellationError()
        }

        let root = MachinePlace.resolve(startFolder: startFolder, home: session.homePath)
        try await smbStore.attach(sftpSession: session, placeID: placeID, rootPath: root)
    }
}

private struct FilesAppFolderError: LocalizedError {
    let folder: FilesAppFolder
    let underlying: Error

    var errorDescription: String? {
        "“\(folder.name)” may have been deleted, or the app it's stored in may need to be opened first. If it keeps happening, remove the folder and add it again.\n\n\(underlying.localizedDescription)"
    }
}

private struct SFTPPlaceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Shows the "trust this server?" alert for an SFTP connection in progress.
private struct HostKeyPrompt: View {
    @ObservedObject var session: SFTPSession

    var body: some View {
        Color.clear
            .hostKeyTrustAlert(challenge: session.pendingHostKey) { trusted in
                session.resolveHostKey(trusted: trusted)
            }
    }
}
