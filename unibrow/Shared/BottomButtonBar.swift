import SwiftUI

/// A bottom strip of equal-width rounded buttons, used under the terminal
/// (Keyboard / Snippets) and in folders (Files / Gallery).
struct BottomButtonBar: View {
    struct Item: Identifiable {
        let title: String
        let systemImage: String
        var isSelected = false
        let action: () -> Void

        var id: String { title }
    }

    let items: [Item]
    let background: Color
    let foreground: Color

    var body: some View {
        HStack(spacing: 10) {
            ForEach(items) { item in
                Button(action: item.action) {
                    Label(item.title, systemImage: item.systemImage)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(item.isSelected ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(foreground.opacity(0.1)))
                        }
                }
                .buttonStyle(.plain)
                .foregroundStyle(item.isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(foreground))
                .accessibilityAddTraits(item.isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(background)
    }
}

/// Shown under the terminal while the keyboard is hidden: one tap brings back
/// either the keyboard or the snippets panel.
struct TerminalBottomBar: View {
    @Environment(\.appTheme) private var theme

    let onShowSnippets: () -> Void
    let onShowKeyboard: () -> Void

    var body: some View {
        BottomButtonBar(
            items: [
                .init(title: "Keyboard", systemImage: "keyboard", action: onShowKeyboard),
                .init(title: "Snippets", systemImage: "curlybraces", action: onShowSnippets),
            ],
            background: theme.terminalBarBackground,
            foreground: theme.terminalForeground
        )
    }
}
