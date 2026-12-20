import SwiftUI

/// Settings → Terminal: the theme, with a preview, then the font, cursor,
/// behavior and keyboard options. Open terminals pick up changes right away.
struct TerminalSettings: View {
    @AppStorage(AppTheme.terminalStorageKey) private var themeID = AppTheme.default.rawValue
    @AppStorage(MacTerminalOptions.optionIsMetaKey) private var optionIsMeta = false
    private var preferences = StoredTerminalPreferences()

    private var theme: AppTheme { AppTheme(rawValue: themeID) ?? .default }

    var body: some View {
        Form {
            Section {
                TerminalPreview(preferences: preferences.value, theme: theme)
                    .listRowBackground(theme.terminalBackground)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 10) {
                    ForEach(AppTheme.allCases) { choice in
                        themeButton(choice)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Theme")
            } footer: {
                Text("A theme colors the terminal and nothing else. A machine can have one of its own: edit the machine to choose it.")
            }

            Section("Text") {
                Picker("Font", selection: preferences.$fontFamily) {
                    ForEach(TerminalFontFamily.allCases) { family in
                        Text(family.title).tag(family)
                    }
                }
                Stepper(value: preferences.$fontSize, in: TerminalPreferences.fontSizeRange) {
                    LabeledContent("Size") {
                        Text("\(preferences.value.fontSize) pt")
                            .monospacedDigit()
                    }
                }
            }

            Section("Cursor") {
                Picker("Shape", selection: preferences.$cursorShape) {
                    ForEach(TerminalCursorShape.allCases) { shape in
                        Text(shape.title).tag(shape)
                    }
                }
                Toggle("Blink", isOn: preferences.$cursorBlinks)
            }

            Section {
                Picker("Bell", selection: preferences.$bell) {
                    ForEach(TerminalBell.allCases) { bell in
                        Text(bell.title).tag(bell)
                    }
                }
                Toggle("Copy on Select", isOn: preferences.$copyOnSelect)
                Picker("Scrollback", selection: preferences.$scrollback) {
                    ForEach(TerminalPreferences.scrollbackOptions, id: \.self) { lines in
                        Text("\(lines.formatted()) Lines").tag(lines)
                    }
                }
            } header: {
                Text("Behavior")
            } footer: {
                Text("The bell rings when a program wants your attention, like when Tab has nothing to complete. Copy on Select copies text as soon as you select it. Scrollback is how many lines you can scroll back through.")
            }

            Section {
                Toggle("Use Option as Meta", isOn: $optionIsMeta)
            } header: {
                Text("Keyboard")
            } footer: {
                Text(optionIsMeta
                     ? "Option with a key sends Escape and then the key, which programs like Emacs and tmux take as Meta. Characters the keyboard keeps behind Option can't be typed."
                     : "Option types what the keyboard keeps behind each key, like @ or | on many layouts. With the arrow keys and Delete it still moves and deletes a word at a time.")
            }
        }
        .formStyle(.grouped)
    }

    private func themeButton(_ choice: AppTheme) -> some View {
        let isChosen = choice == theme
        return Button {
            themeID = choice.rawValue
        } label: {
            VStack(spacing: 4) {
                ThemeSwatch(theme: choice)
                    .padding(3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 2)
                    )
                Text(choice.name)
                    .font(.callout)
                    .foregroundStyle(isChosen ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// A tiny terminal: the theme's background with a prompt in its text color
/// and a cursor block in its cursor color.
struct ThemeSwatch: View {
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 3) {
            Text("~ %")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.terminalForeground)
            RoundedRectangle(cornerRadius: 1)
                .fill(theme.terminalCursor)
                .frame(width: 6, height: 12)
        }
        .frame(width: 64, height: 36)
        .background(theme.terminalBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
        }
    }
}

/// A few lines of made-up shell output in the terminal's colors, font and
/// cursor, so the options show what they do.
private struct TerminalPreview: View {
    let preferences: TerminalPreferences
    let theme: AppTheme

    @State private var cursorVisible = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                prompt
                Text("ls")
            }
            // Folders in blue, a script in green, like a colored `ls`.
            Text("\(folder("Documents"))  \(folder("Movies"))  notes.txt  \(Text("run.sh").foregroundStyle(theme.terminalANSIColor(10)))")
            HStack(spacing: 0) {
                prompt
                cursor
            }
        }
        .font(Font(preferences.font as CTFont))
        .foregroundStyle(theme.terminalForeground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal preview")
        .task(id: preferences.cursorBlinks) {
            cursorVisible = true
            guard preferences.cursorBlinks else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(530))
                cursorVisible.toggle()
            }
        }
    }

    /// "~ $ " with the folder in the theme's blue, like a colored shell prompt.
    private var prompt: some View {
        Text("\(Text("~").foregroundStyle(theme.terminalANSIColor(4))) $ ")
    }

    private func folder(_ name: String) -> Text {
        Text(name).foregroundStyle(theme.terminalANSIColor(12))
    }

    /// Sized from a character so it matches the font, like the real cursor.
    private var cursor: some View {
        Text("M")
            .hidden()
            .overlay(alignment: .bottomLeading) {
                GeometryReader { _ in
                    switch preferences.cursorShape {
                    case .block:
                        theme.terminalCursor
                    case .bar:
                        theme.terminalCursor.frame(width: 2)
                    case .underline:
                        theme.terminalCursor.frame(height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .opacity(cursorVisible ? 1 : 0)
            }
    }
}
