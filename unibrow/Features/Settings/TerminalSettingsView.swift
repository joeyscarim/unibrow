import SwiftUI

/// Settings → Terminal. Nothing to set yet.
struct TerminalSettingsView: View {
    var body: some View {
        ContentUnavailableView(
            "Coming Soon",
            systemImage: "apple.terminal",
            description: Text("Terminal settings will show up here.")
        )
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
    }
}
