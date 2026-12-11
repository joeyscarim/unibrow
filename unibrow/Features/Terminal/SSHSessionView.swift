import SwiftUI

struct SSHSessionView: View {
    @ObservedObject var session: SSHSession
    @StateObject private var keyboard = TerminalKeyboardController()
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore
    @Environment(\.appTheme) private var theme

    @State private var newSnippet: NewSnippetRequest?
    @State private var snippetToEdit: SSHSnippet?
    @State private var folderPrompt: FolderPrompt?
    @State private var folderName = ""

    var body: some View {
        terminal
            .navigationTitle(session.connection.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if session.state == .connected {
                        Button(role: .destructive) {
                            session.disconnect()
                        } label: {
                            Image(systemName: "xmark")
                                .foregroundStyle(.red)
                        }
                        .accessibilityLabel("Disconnect")
                    }
                }
            }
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
                folderPrompt: $folderPrompt,
                folderName: $folderName
            ))
            .hostKeyTrustAlert(challenge: session.pendingHostKey) { trusted in
                session.resolveHostKey(trusted: trusted)
            }
    }

    private var terminal: some View {
        SSHTerminalSurface(session: session, keyboard: keyboard, theme: theme)
            // Breathing room around the text; the backdrop fills it with the terminal color.
            .padding(.horizontal, 6)
            .padding(.top, 4)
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
                folderName = ""
                folderPrompt = .new
            },
            renameFolder: { [weak keyboard] folder in
                keyboard?.hide()
                folderName = folder.name
                folderPrompt = .rename(folder)
            }
        )
        let store = snippetsStore
        let theme = theme
        keyboard.makeSnippetPanel = {
            AnyView(
                SnippetPanel(actions: actions)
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
                .accessibilityLabel("Connecting to \(session.connection.displayAddress)")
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
                Text(message ?? "The session to \(session.connection.displayAddress) has ended.")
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

/// The folder-name prompt: creating a folder or renaming one.
private enum FolderPrompt: Identifiable {
    case new
    case rename(SnippetFolder)

    var id: String {
        switch self {
        case .new: "new"
        case .rename(let folder): folder.id.uuidString
        }
    }

    var title: String {
        switch self {
        case .new: "New Folder"
        case .rename: "Rename Folder"
        }
    }
}

private struct SnippetSheets: ViewModifier {
    @EnvironmentObject private var snippetsStore: SSHSnippetsStore

    @Binding var newSnippet: NewSnippetRequest?
    @Binding var snippetToEdit: SSHSnippet?
    @Binding var folderPrompt: FolderPrompt?
    @Binding var folderName: String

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
            .alert(
                folderPrompt?.title ?? "",
                isPresented: Binding(
                    get: { folderPrompt != nil },
                    set: { if !$0 { folderPrompt = nil } }
                ),
                presenting: folderPrompt
            ) { prompt in
                TextField("Folder name", text: $folderName)
                Button("Cancel", role: .cancel) { }
                Button("Save") {
                    save(prompt)
                }
            }
    }

    private func save(_ prompt: FolderPrompt) {
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch prompt {
        case .new:
            snippetsStore.addFolder(named: name)
        case .rename(let folder):
            snippetsStore.renameFolder(folder, to: name)
        }
    }
}

#Preview {
    NavigationStack {
        SSHSessionView(
            session: SSHSession(
                connection: SavedSSHConnection(name: "Home Server", host: "192.168.1.10", username: "admin"),
                password: ""
            )
        )
        .environmentObject(SSHSnippetsStore())
    }
}
