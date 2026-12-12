import SwiftUI

/// Settings → Terminal: links to its three pages.
struct TerminalSettingsView: View {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @State private var knownHostCount = SSHKnownHostsStore.count
    private var preferences = StoredTerminalPreferences()

    var body: some View {
        List {
            Section {
                NavigationLink {
                    TerminalAppearanceSettingsView()
                } label: {
                    LabeledContent {
                        Text("\(preferences.value.fontFamily.title) · \(preferences.value.fontSize) pt")
                    } label: {
                        Label("Appearance", systemImage: "textformat")
                    }
                }
            } footer: {
                Text("The font, cursor, bell and scrollback.")
            }

            Section {
                NavigationLink {
                    SnippetsSettingsView()
                } label: {
                    LabeledContent {
                        Text("\(snippetsStore.snippets.count)")
                            .monospacedDigit()
                    } label: {
                        Label("Snippets", systemImage: "curlybraces")
                    }
                }
            } footer: {
                Text("Commands you run with one tap from the snippets panel in a terminal.")
            }

            Section {
                NavigationLink {
                    KnownHostsView()
                } label: {
                    LabeledContent {
                        Text("\(knownHostCount)")
                            .monospacedDigit()
                    } label: {
                        Label("Known Hosts", systemImage: "key")
                    }
                }
            } footer: {
                Text("The keys of machines you've trusted. SSH and SFTP check each machine against its key every time they connect.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            knownHostCount = SSHKnownHostsStore.count
        }
    }
}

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
            Text("~ $ ls")
            Text("Documents  Movies  Music")
            HStack(spacing: 0) {
                Text("~ $ ")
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
        TerminalSettingsView()
            .environmentObject(SSHSnippetsStore())
            .environmentObject(MachinesStore())
    }
}
