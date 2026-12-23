import Citadel
import Foundation

/// One row in a window's sidebar.
enum SidebarItem: Codable, Hashable {
    case place(machineID: UUID, placeID: String)
    case favorite(UUID)
    /// The window's shell on a machine.
    case terminal(machineID: UUID)
}

/// A place open in a window: the connection the window browses with, and how
/// transfers (which each make their own connection) reach the same place.
@MainActor
final class PlaceSession {
    let machineID: UUID
    let machineName: String
    let placeID: String
    let placeTitle: String
    /// A share, rather than a machine's disk over SFTP.
    let isShare: Bool
    let fileSystem: any RemoteFileSystem
    /// Where browsing starts: the top of a share, or the home (or start)
    /// folder over SFTP.
    let startPath: String
    /// The address it's connected at, for the window's subtitle.
    let address: String
    let connector: PlaceConnector

    init(
        machineID: UUID,
        machineName: String,
        placeID: String,
        placeTitle: String,
        isShare: Bool,
        fileSystem: any RemoteFileSystem,
        startPath: String,
        address: String,
        connector: PlaceConnector
    ) {
        self.machineID = machineID
        self.machineName = machineName
        self.placeID = placeID
        self.placeTitle = placeTitle
        self.isShare = isShare
        self.fileSystem = fileSystem
        self.startPath = startPath
        self.address = address
        self.connector = connector
    }

    /// Connects to `place` on `machine`. `askToTrust` is shown an SSH
    /// server's key when it's new or has changed.
    static func open(
        _ place: MachinePlace,
        on machine: Machine,
        password: String,
        pool: SSHConnectionPool,
        askToTrust: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) async throws -> PlaceSession {
        switch place {
        case .share(let share):
            guard let saved = machine.smbConnection(for: share) else { throw PlaceError.notSetUp }
            let (fileSystem, host) = try await PlaceConnection.openShare(saved, password: password)
            return PlaceSession(
                machineID: machine.id,
                machineName: machine.name,
                placeID: machine.placeID(of: place),
                placeTitle: place.title,
                isShare: true,
                fileSystem: fileSystem,
                startPath: "/",
                address: host,
                connector: .share(saved, password: password, machineName: machine.name)
            )

        case .sftp(let startFolder):
            guard let connection = machine.sshConnection else { throw PlaceError.notSetUp }
            let opened = try await PlaceConnection.openSFTPForBrowsing(
                connection, password: password, pool: pool, askToTrust: askToTrust
            )
            var shown = connection
            shown.host = opened.host ?? connection.host
            return PlaceSession(
                machineID: machine.id,
                machineName: machine.name,
                placeID: machine.placeID(of: place),
                placeTitle: place.title,
                isShare: false,
                fileSystem: opened.fileSystem,
                startPath: MachinePlace.resolve(startFolder: startFolder, home: opened.home),
                address: shown.displayAddress,
                connector: .sftp(connection, password: password, pool: pool)
            )
        }
    }
}

nonisolated enum PlaceError: LocalizedError {
    case notSetUp
    case noMachine

    var errorDescription: String? {
        switch self {
        case .notSetUp: "This machine isn't set up for that any more."
        case .noMachine: "That machine isn't in the list any more."
        }
    }
}

/// Why a place couldn't be opened, in words, and whether a different password
/// is likely to help.
enum ConnectFailure {
    static func describe(_ error: Error, isShare: Bool, shareName: String?) -> (message: String, isSignIn: Bool) {
        if case SSHClientError.allAuthenticationOptionsFailed = error {
            return ("That username and password weren't accepted.", true)
        }
        if !isShare {
            return (SSHSession.describe(error), false)
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .ECONNREFUSED, .EACCES:
                // The SMB library reports a refused sign-in the same way as a
                // refused connection.
                return ("The machine turned down the sign-in. Check the username and password, and that file sharing is on.", true)
            case .ENOENT:
                let name = shareName.map { "“\($0)”" } ?? "that name"
                return ("There's no share named \(name) on this machine.", false)
            case .ETIMEDOUT, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN:
                return ("The machine didn't answer. Check that it's on and on the same network.\n\n\(posix.localizedDescription)", false)
            default:
                break
            }
        }
        return (FileErrorMessage.describe(error), false)
    }
}
