import Citadel
import CryptoKit
import Foundation
import NIOCore
import NIOSSH

/// A real OpenSSH server on this Mac, so the SFTP code is tested against the
/// server most machines run rather than a stand-in.
///
/// It listens on 127.0.0.1 only, on a port picked at random, and takes one
/// login: a key made for the test and thrown away with it. Nothing in `~/.ssh`
/// is read or changed. It runs as whoever runs the tests, so everything it's
/// asked to do stays inside `root`, a temporary folder.
nonisolated final class LoopbackSSHServer: @unchecked Sendable {
    static let environmentKey = "UNIBROW_SFTP_SERVER_TESTS"

    /// Set `UNIBROW_SFTP_SERVER_TESTS=1` to run the tests that need the server.
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[environmentKey] == "1"
    }

    let port: Int
    let username = NSUserName()
    /// Where the tests keep their files. Paths given to SFTP start here.
    let root: URL
    /// The server's key as OpenSSH writes it: "ssh-ed25519 AAAA…".
    let hostKey: String
    let privateKey: Curve25519.Signing.PrivateKey

    private let folder: URL
    private let process: Process

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("unibrow-tests", isDirectory: true)
            .appendingPathComponent("sshd-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        root = folder.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)

        let hostKeyFile = folder.appendingPathComponent("host_key")
        let clientKeyFile = folder.appendingPathComponent("client_key")
        try Self.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "unibrow-test-host", "-f", hostKeyFile.path])
        try Self.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "unibrow-test-client", "-f", clientKeyFile.path])

        let hostPublic = try String(contentsOf: hostKeyFile.appendingPathExtension("pub"), encoding: .utf8)
        hostKey = hostPublic.split(separator: " ").prefix(2).joined(separator: " ")
        privateKey = try Curve25519.Signing.PrivateKey(sshEd25519: String(contentsOf: clientKeyFile, encoding: .utf8))

        let authorizedKeys = folder.appendingPathComponent("authorized_keys")
        try FileManager.default.copyItem(at: clientKeyFile.appendingPathExtension("pub"), to: authorizedKeys)

        port = try Self.freePort()
        let config = folder.appendingPathComponent("sshd_config")
        try """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(hostKeyFile.path)
        PidFile \(folder.appendingPathComponent("sshd.pid").path)
        AuthorizedKeysFile \(authorizedKeys.path)
        AuthenticationMethods publickey
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        StrictModes no
        Subsystem sftp /usr/libexec/sftp-server
        LogLevel ERROR
        """.write(to: config, atomically: true, encoding: .utf8)

        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        // -D keeps it in the foreground, so stopping this process stops the server.
        process.arguments = ["-D", "-e", "-f", config.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: Self.emptyFile(folder.appendingPathComponent("sshd.log")))
        try process.run()

        guard Self.waitForPort(port) else {
            stop()
            throw ServerError.didNotStart(log: (try? String(contentsOf: folder.appendingPathComponent("sshd.log"), encoding: .utf8)) ?? "")
        }
    }

    deinit {
        stop()
    }

    func stop() {
        if process.isRunning {
            process.terminate()
            // Not `waitUntilExit`, which only returns on the thread that
            // started the process, and a test may end on another one.
            for _ in 0..<250 where process.isRunning { usleep(20_000) }
        }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Connecting

    /// Where `name` is on the server.
    func path(_ name: String = "") -> String {
        name.isEmpty ? root.path : RemotePath.join(root.path, name)
    }

    var authentication: SSHAuthenticationMethod {
        .ed25519(username: username, privateKey: privateKey)
    }

    /// The machine as the app would have it saved.
    func savedConnection(id: UUID = UUID()) -> SavedSSHConnection {
        SavedSSHConnection(id: id, name: "Test Server", host: "127.0.0.1", port: port, username: username)
    }

    /// A new SSH connection with SFTP open on it, checked against the
    /// server's own key. Closing the file system closes the connection.
    func connect(piecesInFlight: Int = SFTPFileSystem.transferPiecesInFlight) async throws -> SFTPFileSystem {
        let client = try await SSHClient.connect(
            host: "127.0.0.1",
            port: port,
            authenticationMethod: authentication,
            hostKeyValidator: .trustedKeys([try NIOSSHPublicKey(openSSHPublicKey: hostKey)]),
            reconnect: .never,
            connectTimeout: .seconds(10)
        )
        let sftp = try await client.openSFTP()
        return SFTPFileSystem(sftp: sftp, piecesInFlight: piecesInFlight) {
            try? await sftp.close()
            try? await client.close()
        }
    }

    // MARK: Files on the server, read and written directly

    @discardableResult
    func write(_ name: String, _ contents: Data) throws -> URL {
        let fileURL = url(name)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: fileURL)
        return fileURL
    }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        try write(name, Data(text.utf8))
    }

    func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(at: url(name), withIntermediateDirectories: true)
    }

    func url(_ name: String) -> URL {
        name.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    func exists(_ name: String) -> Bool {
        (try? url(name).checkResourceIsReachable()) ?? false
    }

    func data(_ name: String) throws -> Data {
        try Data(contentsOf: url(name))
    }

    func text(_ name: String) throws -> String {
        String(decoding: try data(name), as: UTF8.self)
    }

    /// Every file and folder under `root`, as paths from it, sorted.
    func tree() -> [String] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []
        return paths.map { "/" + $0 }.sorted()
    }

    // MARK: Helpers

    enum ServerError: Error, CustomStringConvertible {
        case didNotStart(log: String)
        case toolFailed(String)
        case noFreePort

        var description: String {
            switch self {
            case .didNotStart(let log): "The test SSH server didn't start. \(log)"
            case .toolFailed(let tool): "\(tool) failed."
            case .noFreePort: "Couldn't find a free port for the test SSH server."
            }
        }
    }

    private static func emptyFile(_ url: URL) throws -> URL {
        try Data().write(to: url)
        return url
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        finished.wait()
        guard process.terminationStatus == 0 else { throw ServerError.toolFailed(tool) }
    }

    /// A port nothing is listening on, found by asking the system for one.
    private static func freePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ServerError.noFreePort }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)

        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, length) == 0 && getsockname(descriptor, generic, &length) == 0
            }
        }
        guard bound else { throw ServerError.noFreePort }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private static func waitForPort(_ port: Int) -> Bool {
        for _ in 0..<100 {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return false }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = UInt16(port).bigEndian
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    Darwin.connect(descriptor, generic, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            close(descriptor)
            if connected { return true }
            usleep(50_000)
        }
        return false
    }
}
