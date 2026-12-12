import Foundation

/// A saved command the user can fire into any terminal session with one tap.
struct SSHSnippet: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var command: String
    /// When true, a Return is sent after the command so it runs immediately;
    /// otherwise it's just typed at the prompt for the user to finish.
    var runImmediately: Bool
    /// The folder this snippet lives in, or nil for the top level.
    var folderID: UUID?

    init(id: UUID = UUID(), name: String, command: String, runImmediately: Bool = true, folderID: UUID? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.runImmediately = runImmediately
        self.folderID = folderID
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

    init(id: UUID = UUID(), name: String, emoji: String? = nil) {
        self.id = id
        self.name = name
        self.emoji = emoji
    }

    /// The name with its emoji in front, e.g. "🐧 Bazzite", for plain-text lists.
    var displayName: String {
        guard let emoji else { return name }
        return "\(emoji) \(name)"
    }
}
