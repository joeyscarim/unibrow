import Combine
import SwiftUI

/// One place on a machine, opened in Files: a share over SMB, or the SSH home
/// folder over SFTP. Connects, then shows the top folder.
struct ConnectionFilesView: View {
    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @Environment(\.filesNavigateToDepth) private var navigateToDepth
    let machine: Machine
    let place: MachinePlace

    @State private var showGrid = true
    @State private var phase: ConnectionPhase = .connecting
    /// While connecting over SFTP, so a new host key can be shown for approval.
    @State private var connectingSession: SFTPSession?

    private enum ConnectionPhase: Equatable {
        case connecting
        case connected
        case failed(String)
    }

    private var placeID: String {
        machine.placeID(of: place)
    }

    /// The machine's name when it's the only place, else the place's.
    private var title: String {
        machine.places.count > 1 ? place.title : machine.name
    }

    var body: some View {
        Group {
            switch phase {
            case .connecting:
                ProgressView()
                    .accessibilityLabel("Connecting")

            case .connected:
                SMBDirectoryView(
                    path: smbStore.rootPath,
                    title: title,
                    showGrid: $showGrid
                )
                .navigationDestination(for: SMBDirectoryDestination.self) { destination in
                    SMBDirectoryView(
                        path: destination.path,
                        title: destination.title,
                        showGrid: $showGrid
                    )
                    // Pushed folders don't always inherit this view's
                    // environment, so hand the breadcrumb its values directly.
                    .environment(\.filesRootTitle, title)
                    .environment(\.filesRootPath, smbStore.rootPath)
                    .environment(\.filesNavigateToDepth, navigateToDepth)
                }

            case .failed(let message):
                ContentUnavailableView {
                    Label("Not Connected", systemImage: "externaldrive.badge.questionmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task { await connect() }
                    }
                }
            }
        }
        .environment(\.filesRootTitle, title)
        .environment(\.filesRootPath, smbStore.rootPath)
        .background {
            if let connectingSession {
                HostKeyPrompt(session: connectingSession)
            }
        }
        .task(id: placeID) {
            await connect()
        }
    }

    private func connect() async {
        if smbStore.isActive(placeID: placeID) {
            phase = .connected
            return
        }

        phase = .connecting

        do {
            switch place {
            case .share(let share):
                guard let connection = machine.smbConnection(for: share) else { throw SMBStoreError.notConnected }
                try await smbStore.connect(
                    using: connection,
                    password: machinesStore.password(for: machine, kind: .smb)
                )
            case .sftp(let startFolder):
                try await connectSFTP(startFolder: startFolder)
            }
            guard !Task.isCancelled else { return }
            phase = .connected
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func connectSFTP(startFolder: String?) async throws {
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
