import SwiftUI

/// Picks a machine's terminal theme, or none to follow the app's theme
/// (Settings → Appearance).
struct TerminalThemePicker: View {
    @Binding var selection: AppTheme?
    @Environment(\.appTheme) private var appTheme

    var body: some View {
        List {
            Section {
                row(theme: appTheme, title: "Same as App", subtitle: appTheme.name, isSelected: selection == nil) {
                    selection = nil
                }
            } footer: {
                Text("Follows the theme in Settings → Appearance.")
            }

            Section("Theme") {
                ForEach(AppTheme.allCases) { theme in
                    row(theme: theme, title: theme.name, subtitle: nil, isSelected: selection == theme) {
                        selection = theme
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Terminal Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(theme: AppTheme, title: String, subtitle: String?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ThemeSwatch(theme: theme)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
