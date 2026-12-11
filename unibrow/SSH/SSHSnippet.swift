import Foundation

/// A saved command the user can fire into any terminal session with one tap.
struct SSHSnippet: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var command: String
    /// When true, a Return is sent after the command so it runs immediately;
    /// otherwise it's just typed at the prompt for the user to finish.
    var runImmediately: Bool

    init(id: UUID = UUID(), name: String, command: String, runImmediately: Bool = true) {
        self.id = id
        self.name = name
        self.command = command
        self.runImmediately = runImmediately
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
