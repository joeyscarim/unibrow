import Foundation

struct SavedSSHConnection: Identifiable, Codable, Equatable, Hashable {
    static let defaultPort = 22

    let id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    /// Optional so connections saved before icons existed still decode.
    var icon: ConnectionIcon?
    /// Local/Remote tag. Optional so older saved connections still decode.
    var location: ConnectionLocationSetting?
    /// Every address, in the order to try, for a machine with several. Empty
    /// means just `host`. Not saved: it comes from the machine each time.
    var addresses: [String] = []

    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, username, icon, location
    }

    init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = SavedSSHConnection.defaultPort,
        username: String,
        icon: ConnectionIcon? = nil,
        location: ConnectionLocationSetting? = nil,
        addresses: [String] = []
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.icon = icon
        self.location = location
        self.addresses = addresses
    }

    /// The addresses to choose from when connecting, in order.
    var candidateHosts: [String] {
        let all = ReachableAddress.clean(addresses)
        return all.isEmpty ? [host] : all
    }

    var displayIcon: ConnectionIcon {
        icon ?? .terminalDefault
    }

    /// Passwords never live in UserDefaults; they are stored in the Keychain under this account,
    /// keyed by the stable connection ID so edits to host/username don't orphan the entry.
    var keychainAccount: String {
        "ssh|\(id.uuidString)"
    }

    /// What to call it in "Connecting to …" messages: the address, or the
    /// name when it has several addresses and which one is in use isn't known.
    var connectingLabel: String {
        candidateHosts.count > 1 ? name : displayAddress
    }

    /// e.g. `admin@192.168.1.10` or `admin@nas.local:2222`
    var displayAddress: String {
        let userPrefix = username.isEmpty ? "" : "\(username)@"
        let portSuffix = port == Self.defaultPort ? "" : ":\(port)"
        return "\(userPrefix)\(host)\(portSuffix)"
    }
}
