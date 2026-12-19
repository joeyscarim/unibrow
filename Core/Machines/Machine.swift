import Foundation

/// One computer, with the ways the app can reach it: SMB file sharing, SSH
/// (which also gives SFTP), or both. Files and Terminal both list machines,
/// so a computer is set up once.
///
/// Passwords aren't stored here; they live in the Keychain (see
/// `MachinesStore`).
struct Machine: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var icon: ConnectionIcon?
    /// Local/Remote tag. nil means work it out from the address.
    var location: ConnectionLocationSetting?
    /// Every hostname or IP address, paused or not, in the order to try: say
    /// a home address, then a Tailscale one.
    var allAddresses: [String]
    /// Addresses kept in the list but skipped when connecting, e.g. the home
    /// one turned off to force Tailscale. At least one address stays on.
    var pausedAddresses: [String]
    var smb: SMBService?
    var ssh: SSHService?
    /// Only for machines hidden from Files before SSH got its own Files
    /// switch: keeps their shares hidden. The form shows a switch for it only
    /// when it's off.
    var showSharesInFiles: Bool

    init(
        id: UUID = UUID(),
        name: String,
        icon: ConnectionIcon? = nil,
        location: ConnectionLocationSetting? = nil,
        addresses: [String],
        pausedAddresses: [String] = [],
        smb: SMBService? = nil,
        ssh: SSHService? = nil,
        showSharesInFiles: Bool = true
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.location = location
        self.allAddresses = addresses
        self.pausedAddresses = pausedAddresses
        self.smb = smb
        self.ssh = ssh
        self.showSharesInFiles = showSharesInFiles
    }

    /// The addresses to connect at, in order: every one that isn't paused.
    /// Connecting uses the first that answers (see `ReachableAddress`).
    var addresses: [String] {
        allAddresses.filter { !isPaused($0) }
    }

    func isPaused(_ address: String) -> Bool {
        pausedAddresses.contains { $0.lowercased() == address.lowercased() }
    }

    /// The first address: the one shown when it isn't known which answers.
    var host: String {
        addresses.first ?? ""
    }

    var displayIcon: ConnectionIcon {
        icon ?? (smb == nil && ssh != nil ? .terminalDefault : .filesDefault)
    }

    /// Shown in Files: it has file sharing, or SSH with "Use in Files" on.
    var appearsInFiles: Bool {
        !places.isEmpty
    }

    /// Where Files can browse on this machine: each share, then the SSH home
    /// (or start) folder over SFTP.
    var places: [MachinePlace] {
        var places = showSharesInFiles ? (smb?.shares ?? []).map(MachinePlace.share) : []
        if let ssh, ssh.useInFiles {
            places.append(.sftp(startFolder: ssh.startFolder))
        }
        return places
    }

    func place(withID placeID: String) -> MachinePlace? {
        places.first { self.placeID(of: $0) == placeID }
    }

    /// Names the open place in Files, and its thumbnail cache. A share's is its
    /// ID, unchanged from before machines so cached thumbnails still match.
    func placeID(of place: MachinePlace) -> String {
        switch place {
        case .share(let share): share.id.uuidString
        case .sftp: "sftp-\(id.uuidString)"
        }
    }

    /// Shown in Terminal: it has SSH with "Use in Terminal" on.
    var appearsInTerminal: Bool {
        ssh?.useInTerminal ?? false
    }

    var locationSetting: ConnectionLocationSetting {
        location ?? .automatic
    }

    /// e.g. `nas.local` or `joey@macbook.local:2222`, for list rows.
    var displayAddress: String {
        displayAddress(at: host)
    }

    /// The same at one of its addresses: the one it answers at, say.
    func displayAddress(at address: String) -> String {
        guard var connection = sshConnection else { return address }
        connection.host = address
        return connection.displayAddress
    }

    /// This machine's SSH login in the shape the terminal and SFTP code use.
    /// Its ID is the machine's.
    var sshConnection: SavedSSHConnection? {
        guard let ssh else { return nil }
        return SavedSSHConnection(
            id: id,
            name: name,
            host: host,
            port: ssh.port,
            username: ssh.username,
            icon: icon,
            location: location,
            addresses: addresses
        )
    }

    /// One share in the shape Files' SMB code uses. Its ID is the share's,
    /// which also names its thumbnail cache.
    func smbConnection(for share: SMBShare) -> SavedConnection? {
        guard let smb else { return nil }
        return SavedConnection(
            id: share.id,
            name: share.displayName,
            host: host,
            share: share.name,
            username: smb.username,
            password: "",
            useEncryption: smb.useEncryption,
            icon: icon,
            location: location,
            addresses: addresses
        )
    }

    // Decoded by hand so fields added later can be missing from saved data.
    private enum CodingKeys: String, CodingKey {
        case id, name, icon, location, smb, ssh, pausedAddresses
        case allAddresses = "addresses"
        case showSharesInFiles = "showInFiles"
    }

    /// Saved by builds before SSH had its own Terminal and Files switches.
    private enum LegacyKeys: String, CodingKey {
        case showInTerminal
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try? container.decodeIfPresent(ConnectionIcon.self, forKey: .icon)
        location = try? container.decodeIfPresent(ConnectionLocationSetting.self, forKey: .location)
        allAddresses = try container.decodeIfPresent([String].self, forKey: .allAddresses) ?? []
        pausedAddresses = try container.decodeIfPresent([String].self, forKey: .pausedAddresses) ?? []
        smb = try container.decodeIfPresent(SMBService.self, forKey: .smb)
        ssh = try container.decodeIfPresent(SSHService.self, forKey: .ssh)
        showSharesInFiles = try container.decodeIfPresent(Bool.self, forKey: .showSharesInFiles) ?? true

        // Before SSH had its own switches, one per tab hid the whole machine
        // (only those builds saved `showInTerminal`). Carry a hidden tab over
        // to the SSH switches, so nothing reappears.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if let showInTerminal = try legacy.decodeIfPresent(Bool.self, forKey: .showInTerminal) {
            if !showInTerminal { ssh?.useInTerminal = false }
            if !showSharesInFiles { ssh?.useInFiles = false }
        }
    }
}

/// SMB file sharing on a machine: one login, any number of shares.
struct SMBService: Codable, Equatable, Hashable {
    var username: String
    var useEncryption: Bool
    var shares: [SMBShare]
    /// Where the password was kept before machines existed. Used only if the
    /// machine's own Keychain item is missing.
    var legacyPasswordAccount: String?

    init(username: String, useEncryption: Bool = false, shares: [SMBShare] = [], legacyPasswordAccount: String? = nil) {
        self.username = username
        self.useEncryption = useEncryption
        self.shares = shares
        self.legacyPasswordAccount = legacyPasswordAccount
    }
}

/// One shared folder on a machine, e.g. "media".
struct SMBShare: Identifiable, Codable, Equatable, Hashable {
    /// Kept from the old Files connection when migrated, so cached thumbnails
    /// (keyed by this ID) stay valid.
    let id: UUID
    /// The share's name on the server.
    var name: String
    /// What the old Files connection was called, when that said more than the
    /// share name (e.g. "NAS Movies" for share "media").
    var label: String?
    /// Where the share lives on the machine's own disk, e.g. "/Users/joey".
    /// Lets transfers run directly on the machine later.
    var localPath: String?

    init(id: UUID = UUID(), name: String, label: String? = nil, localPath: String? = nil) {
        self.id = id
        self.name = name
        self.label = label
        self.localPath = localPath
    }

    var displayName: String {
        label ?? name
    }
}

/// SSH on a machine. Also gives SFTP, for browsing files and Send To.
struct SSHService: Codable, Equatable, Hashable {
    static let defaultPort = 22

    var port: Int
    var username: String
    /// Opens terminals: the machine is listed in Terminal.
    var useInTerminal: Bool
    /// Browsed over SFTP: the machine's home (or start) folder is a place in Files.
    var useInFiles: Bool
    /// The color theme for this machine's terminal (an `AppTheme` raw value).
    /// nil follows the app's theme.
    var terminalTheme: String?
    /// Where SFTP browsing opens. nil means the home folder.
    var startFolder: String?
    /// Where the password was kept before machines existed. Used only if the
    /// machine's own Keychain item is missing.
    var legacyPasswordAccount: String?

    init(
        port: Int = SSHService.defaultPort,
        username: String,
        useInTerminal: Bool = true,
        useInFiles: Bool = true,
        terminalTheme: String? = nil,
        startFolder: String? = nil,
        legacyPasswordAccount: String? = nil
    ) {
        self.port = port
        self.username = username
        self.useInTerminal = useInTerminal
        self.useInFiles = useInFiles
        self.terminalTheme = terminalTheme
        self.startFolder = startFolder
        self.legacyPasswordAccount = legacyPasswordAccount
    }

    // Decoded by hand so the switches default to on for saved data without them.
    private enum CodingKeys: String, CodingKey {
        case port, username, useInTerminal, useInFiles, terminalTheme, startFolder, legacyPasswordAccount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? Self.defaultPort
        username = try container.decode(String.self, forKey: .username)
        useInTerminal = try container.decodeIfPresent(Bool.self, forKey: .useInTerminal) ?? true
        useInFiles = try container.decodeIfPresent(Bool.self, forKey: .useInFiles) ?? true
        terminalTheme = try container.decodeIfPresent(String.self, forKey: .terminalTheme)
        startFolder = try container.decodeIfPresent(String.self, forKey: .startFolder)
        legacyPasswordAccount = try container.decodeIfPresent(String.self, forKey: .legacyPasswordAccount)
    }
}

/// Somewhere to browse on a machine in Files.
enum MachinePlace: Hashable {
    case share(SMBShare)
    /// Over SFTP, starting in the SSH user's home folder, or `startFolder`.
    case sftp(startFolder: String?)

    var title: String {
        switch self {
        case .share(let share):
            return share.displayName
        case .sftp(let startFolder):
            guard let startFolder, !startFolder.isEmpty, startFolder != "~" else { return "Home" }
            let name = (startFolder as NSString).lastPathComponent
            return name.isEmpty || name == "/" ? "/" : name
        }
    }

    /// The folder an SFTP place opens in. Empty means home; "~/x" and
    /// relative paths are under home.
    static func resolve(startFolder: String?, home: String) -> String {
        guard let folder = startFolder?.trimmingCharacters(in: .whitespacesAndNewlines),
              !folder.isEmpty, folder != "~" else {
            return home
        }
        if folder.hasPrefix("~/") {
            return join(home, String(folder.dropFirst(2)))
        }
        return folder.hasPrefix("/") ? folder : join(home, folder)
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }
}
