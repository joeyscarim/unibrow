import SwiftUI

struct SSHSessionView: View {
    @ObservedObject var session: SSHSession
    @StateObject private var keyboard = TerminalKeyboardController()
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @Environment(\.appTheme) private var theme
    private let terminalPreferences = StoredTerminalPreferences()

    @State private var newSnippet: NewSnippetRequest?
    @State private var snippetToEdit: SSHSnippet?
    @State private var folderPrompt: FolderPrompt?

    var body: some View {
        terminal
            .navigationTitle(session.connection.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                configureSnippetPanel()
                if session.state == .idle {
                    session.connect()
                }
            }
            .onChange(of: theme) { _, _ in
                configureSnippetPanel()
            }
            .modifier(SnippetSheets(
                newSnippet: $newSnippet,
                snippetToEdit: $snippetToEdit,
                folderPrompt: $folderPrompt
            ))
            .hostKeyTrustAlert(challenge: session.pendingHostKey) { trusted in
                session.resolveHostKey(trusted: trusted)
            }
    }

    private var terminal: some View {
        SSHTerminalSurface(
            session: session,
            keyboard: keyboard,
            theme: theme,
            preferences: terminalPreferences.value
        )
            // Breathing room around the text; the backdrop fills it with the terminal color.
            .padding(.horizontal, 6)
            .padding(.top, 4)
            // Keeps the last line off the key bar when the keyboard is up.
            .padding(.bottom, 10)
            .background { keyboardBackdrop }
            .overlay {
                statusOverlay
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Keyed off the keyboard frame (not focus) so the bar and the space the
                // keyboard frees up change in the same layout pass.
                if session.state == .connected && keyboard.keyboardOverlap == 0 {
                    TerminalBottomBar(
                        onShowSnippets: { keyboard.showSnippets() },
                        onShowKeyboard: { keyboard.showKeyboard() }
                    )
                }
            }
    }

    /// What shows behind the keyboard area. The glass keyboard has rounded corners
    /// with gaps beside them under the key bar, so paint that area in the bar color
    /// (leaving the top of the key bar alone so its own rounded corners still show).
    private var keyboardBackdrop: some View {
        ZStack(alignment: .bottom) {
            theme.terminalBackground
            if keyboard.keyboardOverlap > 0 {
                theme.terminalBarBackground
                    .frame(height: max(0, keyboard.keyboardOverlap - 20))
            }
        }
        .ignoresSafeArea()
    }

    /// Gives the keyboard controller a fresh panel builder (re-run when the theme changes,
    /// since the panel lives outside this view's environment).
    private func configureSnippetPanel() {
        let actions = SnippetPanelActions(
            run: { [session, weak keyboard] snippet in
                session.send(snippet.terminalBytes)
                // Type-only snippets are meant to be finished by hand, so bring the keyboard up.
                if !snippet.runImmediately {
                    keyboard?.showKeyboard()
                }
            },
            addSnippet: { [weak keyboard] folderID in
                keyboard?.hide()
                newSnippet = NewSnippetRequest(folderID: folderID)
            },
            editSnippet: { [weak keyboard] snippet in
                keyboard?.hide()
                snippetToEdit = snippet
            },
            addFolder: { [weak keyboard] in
                keyboard?.hide()
                folderPrompt = .new
            },
            editFolder: { [weak keyboard] folder in
                keyboard?.hide()
                folderPrompt = .edit(folder)
            }
        )
        let store = snippetsStore
        let theme = theme
        let machineID = session.connection.id
        keyboard.makeSnippetPanel = {
            AnyView(
                SnippetPanel(machineID: machineID, actions: actions)
                    .environmentObject(store)
                    .environment(\.appTheme, theme)
                    .tint(theme.accent)
            )
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch session.state {
        case .idle, .connecting:
            ProgressView()
                .tint(theme.terminalForeground)
                .accessibilityLabel("Connecting to \(session.connection.connectingLabel)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.terminalBackground)

        case .connected:
            EmptyView()

        case .closed(let message):
            ContentUnavailableView {
                Label(
                    message == nil ? "Disconnected" : "Connection Failed",
                    systemImage: message == nil ? "bolt.horizontal.circle" : "exclamationmark.triangle"
                )
            } description: {
                ErrorMessageText(message ?? "The session to \(session.connection.connectingLabel) has ended.")
            } actions: {
                Button("Reconnect") {
                    session.connect()
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial)
            .environment(\.colorScheme, theme.isDarkTerminal ? .dark : .light)
        }
    }
}

/// Asks for a new snippet, optionally inside a folder.
private struct NewSnippetRequest: Identifiable {
    let id = UUID()
    let folderID: UUID?
}

/// The folder sheet: creating a folder or editing one.
private enum FolderPrompt: Identifiable {
    case new
    case edit(SnippetFolder)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let folder): folder.id.uuidString
        }
    }
}

private struct SnippetSheets: ViewModifier {
    @Binding var newSnippet: NewSnippetRequest?
    @Binding var snippetToEdit: SSHSnippet?
    @Binding var folderPrompt: FolderPrompt?

    func body(content: Content) -> some View {
        content
            .sheet(item: $newSnippet) { request in
                NavigationStack {
                    EditSnippetView(folderID: request.folderID)
                }
            }
            .sheet(item: $snippetToEdit) { snippet in
                NavigationStack {
                    EditSnippetView(snippetToEdit: snippet)
                }
            }
            .sheet(item: $folderPrompt) { prompt in
                NavigationStack {
                    switch prompt {
                    case .new:
                        EditSnippetFolderView()
                    case .edit(let folder):
                        EditSnippetFolderView(folderToEdit: folder)
                    }
                }
            }
    }
}

#Preview {
    NavigationStack {
        SSHSessionView(
            session: SSHSession(
                connection: SavedSSHConnection(name: "Home Server", host: "192.168.1.10", username: "admin"),
                password: "",
                pool: SSHConnectionPool()
            )
        )
        .environmentObject(SSHSnippetsStore())
        .environmentObject(MachinesStore())
    }
}
