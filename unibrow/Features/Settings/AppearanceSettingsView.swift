import SwiftUI

/// The row in Settings that opens the Appearance page, showing the current theme.
struct AppearanceSettingsRow: View {
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.default.rawValue

    private var theme: AppTheme { AppTheme(rawValue: themeID) ?? .default }

    var body: some View {
        NavigationLink {
            AppearanceSettingsView()
        } label: {
            LabeledContent {
                Text(theme.name)
            } label: {
                Label("Appearance", systemImage: "paintpalette")
            }
        }
    }
}

/// Settings → Appearance: light/dark mode, the color theme list, and the app icon.
struct AppearanceSettingsView: View {
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.default.rawValue
    @AppStorage(AppAppearance.storageKey) private var appearanceID = AppAppearance.system.rawValue

    var body: some View {
        List {
            sections
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var sections: some View {
        Section("Mode") {
            Picker("Mode", selection: $appearanceID) {
                ForEach(AppAppearance.allCases) { appearance in
                    Text(appearance.title).tag(appearance.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }

        Section("Theme") {
            ForEach(AppTheme.allCases) { theme in
                Button {
                    themeID = theme.rawValue
                } label: {
                    HStack(spacing: 14) {
                        ThemeSwatch(theme: theme)

                        Text(theme.name)
                            .foregroundStyle(.primary)

                        Spacer()

                        if theme.rawValue == themeID {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(theme.rawValue == themeID ? .isSelected : [])
            }
        }

        AppIconSection()
    }
}

/// A tiny terminal preview: the theme's background with a prompt in its text
/// color and a cursor block in its accent.
private struct ThemeSwatch: View {
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 3) {
            Text("~ %")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.terminalForeground)

            RoundedRectangle(cornerRadius: 1)
                .fill(Color(uiColor: theme.terminalCursorUIColor))
                .frame(width: 6, height: 12)
        }
        .frame(width: 52, height: 34)
        .background(theme.terminalBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .fill(theme.accent)
                .frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
                .offset(x: 4, y: 4)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
    }
}
