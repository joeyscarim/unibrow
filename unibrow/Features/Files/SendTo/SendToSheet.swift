import SwiftUI
import Combine

/// Long-press a file → Send to…: pick a machine with SSH, browse to a folder
/// over SFTP, and copy the file there (through the phone).
struct SendToSheet: View {
    let item: SMBItem

    @EnvironmentObject private var smbStore: SMBStore
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var coordinator: SendToCoordinator
    @State private var path: [SendToRoute] = []

    init(item: SMBItem) {
        self.item = item
        _coordinator = StateObject(wrappedValue: SendToCoordinator(item: item))
    }

    var body: some View {
        Group {
            if let transfer = coordinator.transfer {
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
                        }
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
            Text("A file with this name is already in that folder. Keep Both saves this one with a number added to its name.")
        }
        .onDisappear {
            coordinator.close()
        }
    }

    /// Every machine with SSH, including ones hidden from the Terminal tab.
    private var destinations: [SavedSSHConnection] {
        machinesStore.machines.compactMap(\.sshConnection)
    }

    private var machineList: some View {
        List {
            Section("Sending") {
                HStack(spacing: 12) {
                    Image(systemName: "doc.fill")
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
                if destinations.isEmpty {
                    ContentUnavailableView(
                        "No Machines with SSH",
                        systemImage: "apple.terminal",
                        description: Text("Turn on SSH for a machine in the Machines tab to send files to it.")
                    )
                } else {
                    ForEach(destinations) { connection in
                        NavigationLink(value: SendToRoute(connection: connection, folder: nil)) {
                            HStack(spacing: 12) {
                                ConnectionIconView(icon: connection.displayIcon, size: 34)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(connection.name)
                                        ConnectionLocationBadge(
                                            host: connection.host,
                                            setting: connection.location ?? .automatic
                                        )
                                    }
                                    Text(connection.displayAddress)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Send To")
            } footer: {
                Text("Files are sent over SFTP using the machine's SSH login. They pass through this phone, so keep the app open until the transfer finishes.")
            }
        }
        .navigationTitle("Send To")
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

    let item: SMBItem
    @Published var transfer: FileTransfer?
    @Published var conflict: Conflict?

    /// One SFTP connection at a time; opening another machine closes the last.
    private var session: SFTPSession?

    init(item: SMBItem) {
        self.item = item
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
            start(name: item.name, folder: folder, session: session, replace: false, smbStore: smbStore)
        }
    }

    func resolveConflict(_ choice: ConflictChoice, smbStore: SMBStore) {
        guard let conflict else { return }
        self.conflict = nil

        switch choice {
        case .replace:
            start(name: conflict.name, folder: conflict.folder, session: conflict.session, replace: true, smbStore: smbStore)
        case .keepBoth:
            Task {
                let name = await conflict.session.availableName(for: conflict.name, in: conflict.folder)
                start(name: name, folder: conflict.folder, session: conflict.session, replace: false, smbStore: smbStore)
            }
        }
    }

    func close() {
        transfer?.cancel()
        session?.disconnect()
        session = nil
    }

    private func start(name: String, folder: String, session: SFTPSession, replace: Bool, smbStore: SMBStore) {
        guard let sftp = session.sftp else { return }

        let transfer = FileTransfer(
            fileName: name,
            totalBytes: item.size ?? 0,
            destinationDescription: "\(session.connection.name) · \(Self.displayPath(folder, home: session.homePath))"
        )
        self.transfer = transfer

        let item = item
        transfer.start(
            read: { range in try await smbStore.readFile(item, range: range) },
            sftp: sftp,
            destinationPath: SFTPSession.join(folder, name),
            replaceExisting: replace
        )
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
                Text(message)
            } actions: {
                Button("Try Again") {
                    session.connect(password: machinesStore.password(forMachineID: session.connection.id, kind: .ssh))
                }
            }

        case .connected:
            if let loadError {
                ContentUnavailableView("Couldn't Open Folder", systemImage: "folder.badge.questionmark", description: Text(loadError))
            } else if let entries {
                List {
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

    private var sendBar: some View {
        Button {
            isSending = true
            Task {
                await coordinator.send(to: currentFolder, via: session, smbStore: smbStore)
                isSending = false
            }
        } label: {
            Label("Send Here", systemImage: "paperplane.fill")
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

            Button {
                if transfer.phase == .running {
                    transfer.cancel()
                } else {
                    onDone()
                }
            } label: {
                Text(transfer.phase == .running ? "Cancel" : "Done")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(transfer.phase == .running)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var title: String {
        switch transfer.phase {
        case .running: "Sending…"
        case .finished: "Sent"
        case .failed: "Couldn't Send"
        case .cancelled: "Cancelled"
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch transfer.phase {
        case .running:
            Image(systemName: "paperplane.circle.fill").foregroundStyle(.tint)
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
            return text
        case .finished:
            return "\(total) sent."
        case .failed(let message):
            return message
        case .cancelled:
            return "Nothing was saved on the other computer."
        }
    }
}
