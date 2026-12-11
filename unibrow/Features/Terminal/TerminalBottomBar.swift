import SwiftUI

/// Shown under the terminal while the keyboard is hidden: one tap brings back
/// either the keyboard or the snippets panel.
struct TerminalBottomBar: View {
    @Environment(\.appTheme) private var theme

    let onShowSnippets: () -> Void
    let onShowKeyboard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            barButton("Keyboard", systemImage: "keyboard", action: onShowKeyboard)
            barButton("Snippets", systemImage: "curlybraces", action: onShowSnippets)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.terminalBarBackground)
    }

    private func barButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    theme.terminalForeground.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.terminalForeground)
    }
}
