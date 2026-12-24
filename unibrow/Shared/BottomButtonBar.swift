import SwiftUI

/// A bottom strip of equal-width rounded buttons, used under the terminal
/// (Keyboard / Snippets / Mouse) and in folders (Files / Gallery).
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
    /// Shows just the icons; the titles stay for VoiceOver.
    var iconsOnly = false

    var body: some View {
        HStack(spacing: 10) {
            ForEach(items) { item in
                Button(action: item.action) {
                    label(item)
                        .font(.subheadline.weight(.medium))
                        // Stretches to the tallest button (see fixedSize below),
                        // so a short symbol like the keyboard doesn't make a
                        // shorter button.
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(background)
    }

    @ViewBuilder
    private func label(_ item: Item) -> some View {
        if iconsOnly {
            Image(systemName: item.systemImage)
                .accessibilityLabel(item.title)
        } else {
            Label(item.title, systemImage: item.systemImage)
        }
    }
}

/// Shown under the terminal while the keyboard is hidden: one tap brings back
/// the keyboard, the snippets panel or the touchpad.
struct TerminalBottomBar: View {
    @Environment(\.appTheme) private var theme

    let onShowSnippets: () -> Void
    let onShowKeyboard: () -> Void
    let onShowTouchpad: () -> Void

    var body: some View {
        BottomButtonBar(
            items: [
                .init(title: "Keyboard", systemImage: "apple.terminal", action: onShowKeyboard),
                .init(title: "Snippets", systemImage: "curlybraces", action: onShowSnippets),
                .init(title: "Mouse", systemImage: "computermouse", action: onShowTouchpad),
            ],
            background: theme.terminalBarBackground,
            foreground: theme.terminalForeground,
            iconsOnly: true
        )
    }
}

