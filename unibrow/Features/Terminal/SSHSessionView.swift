import SwiftUI

/// Placeholder for the interactive shell. Once an SSH client + terminal emulator package is added,
/// this view will open the session and host the terminal surface.
struct SSHSessionView: View {
    let connection: SavedSSHConnection

    var body: some View {
        ContentUnavailableView {
            Label(connection.name, systemImage: "apple.terminal")
        } description: {
            Text(connection.displayAddress)
                .monospaced()
            Text("SSH sessions are coming soon.")
        }
        .navigationTitle(connection.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        SSHSessionView(
            connection: SavedSSHConnection(name: "Home Server", host: "192.168.1.10", username: "joey")
        )
    }
}
