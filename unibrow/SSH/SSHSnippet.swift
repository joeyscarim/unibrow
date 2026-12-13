import Foundation

/// A saved command the user can fire into any terminal session with one tap.
struct SSHSnippet: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var command: String
    /// When true, a Return is sent after the command so it runs immediately;
    /// otherwise it's just typed at the prompt for the user to finish.
    var runImmediately: Bool
    /// The folder this snippet lives in, or nil for the top level. Where it
    /// shows is up to the folder; top-level snippets show on every machine.
    var folderID: UUID?
    /// Shown under Quick Actions in the Terminal tab, where tapping it runs
    /// it on the machine and shows what it printed.
    var isQuickAction: Bool

    init(
        id: UUID = UUID(),
        name: String,
        command: String,
        runImmediately: Bool = true,
        folderID: UUID? = nil,
        isQuickAction: Bool = false
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.runImmediately = runImmediately
        self.folderID = folderID
        self.isQuickAction = isQuickAction
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, command, runImmediately, folderID, isQuickAction
    }

    /// Quick actions were briefly called favorites.
    private enum LegacyKeys: String, CodingKey {
        case isFavorite
    }

    /// Snippets saved (or backed up) before quick actions existed decode as not quick actions.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        command = try container.decode(String.self, forKey: .command)
        runImmediately = try container.decode(Bool.self, forKey: .runImmediately)
        folderID = try container.decodeIfPresent(UUID.self, forKey: .folderID)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        isQuickAction = try container.decodeIfPresent(Bool.self, forKey: .isQuickAction)
            ?? legacy.decodeIfPresent(Bool.self, forKey: .isFavorite)
            ?? false
    }

    var displayName: String {
        name.isEmpty ? command : name
    }

    /// Bytes to write to the PTY. Multi-line snippets use CR line endings like a real keypress.
    var terminalBytes: [UInt8] {
        let normalized = command
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r")
        return Array(normalized.utf8) + (runImmediately ? [0x0D] : [])
    }
}

/// A named group of snippets.
struct SnippetFolder: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    /// Shown instead of the folder icon when set. Optional so folders saved
    /// before emoji existed still decode.
    var emoji: String?
    /// The one machine whose terminal shows this folder, or nil for every
    /// machine. Optional so older folders decode (as every machine).
    var machineID: UUID?

    init(id: UUID = UUID(), name: String, emoji: String? = nil, machineID: UUID? = nil) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.machineID = machineID
    }

    /// Whether the folder shows in the snippets panel of this machine's terminal.
    func shows(onMachine id: UUID) -> Bool {
        machineID == nil || machineID == id
    }

    /// The name with its emoji in front, e.g. "🐧 Bazzite", for plain-text lists.
    var displayName: String {
        guard let emoji else { return name }
        return "\(emoji) \(name)"
    }
}
