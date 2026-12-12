import Foundation
import Combine
import Citadel
import NIOCore

/// An SFTP connection (file access over SSH) to one saved SSH connection, used
/// to browse for a destination and upload files. Uses the same host-key trust
/// flow as the terminal.
@MainActor
final class SFTPSession: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?
    /// The folder SFTP starts in, usually the user's home folder.
    @Published private(set) var homePath = "/"

    let connection: SavedSSHConnection

    private var client: SSHClient?
    private(set) var sftp: SFTPClient?
    /// The same connection for browsing, shared with the Files code.
    private(set) var fileSystem: SFTPFileSystem?
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    /// The connection attempt in progress. The session owns it rather than the
    /// screen, so a view update or leaving the screen can't strand it halfway.
    private var connectTask: Task<Void, Never>?

    init(connection: SavedSSHConnection) {
        self.connection = connection
    }

    // MARK: - Connection

    /// Starts connecting unless already connecting or connected.
    func connect(password: String) {
        guard state != .connecting, state != .connected else { return }
        state = .connecting
        connectTask = Task { await performConnect(password: password) }
    }

    private func performConnect(password: String) async {
        let validator = TOFUHostKeyValidator(host: connection.host, port: connection.port) { [weak self] challenge in
            await self?.askToTrust(challenge) ?? false
        }

        do {
            let client = try await SSHClient.connect(
                host: connection.host,
                port: connection.port,
                authenticationMethod: .passwordBased(username: connection.username, password: password),
                hostKeyValidator: .custom(validator),
                reconnect: .never,
                connectTimeout: .seconds(15)
            )
            let sftp = try await client.openSFTP()
            let home = (try? await sftp.getRealPath(atPath: ".")) ?? "/"

            // Cancelled only by `disconnect`, which has already reset the state.
            guard !Task.isCancelled else {
                try? await sftp.close()
                try? await client.close()
                return
            }

            self.client = client
            self.sftp = sftp
            self.fileSystem = SFTPFileSystem(sftp: sftp)
            homePath = home
            state = .connected
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(SSHSession.describe(error))
        }
        connectTask = nil
    }

    func disconnect() {
        connectTask?.cancel()
        connectTask = nil
        resolveHostKey(trusted: false)
        let sftp = sftp
        let client = client
        let fileSystem = fileSystem
        self.sftp = nil
        self.client = nil
        self.fileSystem = nil
        state = .idle
        Task {
            await fileSystem?.close()
            try? await sftp?.close()
            try? await client?.close()
        }
    }

    // MARK: - Files

    func list(_ path: String, hidingHiddenFiles: Bool) async throws -> [RemoteFileEntry] {
        guard let fileSystem else { throw SFTPSessionError.notConnected }
        return try await fileSystem.contentsOfDirectory(at: path)
            .filter { !hidingHiddenFiles || !$0.name.hasPrefix(".") }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func exists(_ path: String) async -> Bool {
        guard let sftp else { return false }
        return (try? await sftp.getAttributes(at: path)) != nil
    }

    func makeDirectory(_ path: String) async throws {
        try await requireSFTP().createDirectory(atPath: path)
    }

    /// A free name in `folder` for `name`, e.g. "photo 2.jpg" if "photo.jpg" is taken.
    func availableName(for name: String, in folder: String) async -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for number in 2...999 {
            let candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            if await !exists(Self.join(folder, candidate)) {
                return candidate
            }
        }
        return "\(base) \(UUID().uuidString.prefix(6))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    func requireSFTP() throws -> SFTPClient {
        guard let sftp else { throw SFTPSessionError.notConnected }
        return sftp
    }

    static func join(_ folder: String, _ name: String) -> String {
        SFTPFileSystem.join(folder, name)
    }

    // MARK: - Host key approval

    func resolveHostKey(trusted: Bool) {
        pendingHostKey = nil
        hostKeyContinuation?.resume(returning: trusted)
        hostKeyContinuation = nil
    }

    private func askToTrust(_ challenge: SSHHostKeyChallenge) async -> Bool {
        resolveHostKey(trusted: false)
        return await withCheckedContinuation { continuation in
            hostKeyContinuation = continuation
            pendingHostKey = challenge
        }
    }
}

enum SFTPSessionError: LocalizedError {
    case notConnected

    var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected to the server."
        }
    }
}
