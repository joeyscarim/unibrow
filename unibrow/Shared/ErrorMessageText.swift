import SwiftUI

/// An error message for a `ContentUnavailableView`'s description, smaller than
/// its default. Anything after a blank line is the technical detail, like the
/// underlying error, and goes smaller still.
struct ErrorMessageText: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        let parts = message.components(separatedBy: "\n\n")
        VStack(spacing: 8) {
            Text(parts[0])
                .font(.subheadline)
            if parts.count > 1 {
                Text(parts.dropFirst().joined(separator: "\n\n"))
                    .font(.caption)
            }
        }
        .textSelection(.enabled)
    }
}
