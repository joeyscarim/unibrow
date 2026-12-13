import SwiftUI

/// Settings → Terminal → Appearance: a live preview, then the font, cursor and
/// behavior options. Open terminals pick up changes right away.
struct TerminalAppearanceSettingsView: View {
    @Environment(\.appTheme) private var theme
    private var preferences = StoredTerminalPreferences()

    var body: some View {
        List {
            Section {
                TerminalPreviewView(preferences: preferences.value, theme: theme)
                    .listRowBackground(theme.terminalBackground)
            }

            Section("Text") {
                Picker(selection: preferences.$fontFamily) {
                    ForEach(TerminalFontFamily.allCases) { family in
                        Text(family.title).tag(family)
                    }
                } label: {
                    Label("Font", systemImage: "textformat")
                }

                Stepper(value: preferences.$fontSize, in: TerminalPreferences.fontSizeRange) {
                    LabeledContent {
                        Text("\(preferences.value.fontSize) pt")
                            .monospacedDigit()
                    } label: {
                        Label("Size", systemImage: "textformat.size")
                    }
                }
            }

            Section("Cursor") {
                Picker(selection: preferences.$cursorShape) {
                    ForEach(TerminalCursorShape.allCases) { shape in
                        Text(shape.title).tag(shape)
                    }
                } label: {
                    Label("Shape", systemImage: "character.cursor.ibeam")
                }

                Toggle(isOn: preferences.$cursorBlinks) {
                    Label("Blink", systemImage: "light.max")
                }
            }

            Section {
                Picker(selection: preferences.$bell) {
                    ForEach(TerminalBell.allCases) { bell in
                        Text(bell.title).tag(bell)
                    }
                } label: {
                    Label("Bell", systemImage: "bell")
                }

                Toggle(isOn: preferences.$copyOnSelect) {
                    Label("Copy on Select", systemImage: "doc.on.doc")
                }

                Picker(selection: preferences.$scrollback) {
                    ForEach(TerminalPreferences.scrollbackOptions, id: \.self) { lines in
                        Text("\(lines.formatted()) Lines").tag(lines)
                    }
                } label: {
                    Label("Scrollback", systemImage: "scroll")
                }
            } header: {
                Text("Behavior")
            } footer: {
                Text("The bell rings when a program wants your attention, like when Tab has nothing to complete. Copy on Select copies text as soon as you select it. Scrollback is how many lines you can scroll back through.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A few lines of fake shell output in the terminal's colors, font and cursor,
/// so the options above show what they do.
private struct TerminalPreviewView: View {
    let preferences: TerminalPreferences
    let theme: AppTheme

    @State private var cursorVisible = true

    private var font: Font { Font(preferences.font) }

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
        .font(font)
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
                GeometryReader { proxy in
                    let color = Color(uiColor: theme.terminalCursorUIColor)
                    switch preferences.cursorShape {
                    case .block:
                        color
                    case .bar:
                        color.frame(width: 2)
                    case .underline:
                        color.frame(height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .opacity(cursorVisible ? 1 : 0)
            }
    }
}

#Preview {
    NavigationStack {
        TerminalAppearanceSettingsView()
    }
}
