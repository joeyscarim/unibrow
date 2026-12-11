import SwiftUI

struct SSHSessionView: View {
    @ObservedObject var session: SSHSession

    @State private var isManagingSnippets = false
    @State private var isAddingSnippet = false
    @State private var snippetToEdit: SSHSnippet?

    var body: some View {
        terminal
            .navigationTitle(session.connection.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if session.state == .connected {
                        Button("Disconnect", role: .destructive) {
                            session.disconnect()
                        }
                    }
                }
            }
            .onAppear {
                if session.state == .idle {
                    session.connect()
                }
            }
            .modifier(SnippetSheets(
                isManagingSnippets: $isManagingSnippets,
                isAddingSnippet: $isAddingSnippet,
                snippetToEdit: $snippetToEdit,
                onRun: runAction
            ))
            .alert(
                hostKeyAlertTitle,
                isPresented: hostKeyAlertBinding,
                presenting: session.pendingHostKey
            ) { challenge in
                if challenge.isChangedKey {
                    Button("Trust New Key", role: .destructive) {
                        session.resolveHostKey(trusted: true)
                    }
                } else {
                    Button("Trust") {
                        session.resolveHostKey(trusted: true)
                    }
                }
                Button("Cancel", role: .cancel) {
                    session.resolveHostKey(trusted: false)
                }
            } message: { challenge in
                Text(hostKeyAlertMessage(challenge))
            }
    }

    private var terminal: some View {
        SSHTerminalSurface(session: session)
            .background(Color.black)
            .overlay {
                statusOverlay
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                snippetBar
            }
    }

    @ViewBuilder
    private var snippetBar: some View {
        if session.state == .connected {
            SnippetBar(
                isEnabled: true,
                onRun: { session.send($0.terminalBytes) },
                onAdd: { isAddingSnippet = true },
                onEdit: { snippetToEdit = $0 },
                onManage: { isManagingSnippets = true }
            )
        }
    }

    private var runAction: ((SSHSnippet) -> Void)? {
        guard session.state == .connected else { return nil }
        let session = session
        return { snippet in session.send(snippet.terminalBytes) }
    }

    private var hostKeyAlertBinding: Binding<Bool> {
        Binding(
            get: { session.pendingHostKey != nil },
            set: { isPresented in
                if !isPresented, session.pendingHostKey != nil {
                    session.resolveHostKey(trusted: false)
                }
            }
        )
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch session.state {
        case .idle, .connecting:
            VStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                Text("Connecting to \(session.connection.displayAddress)…")
                    .font(.callout)
                    .monospaced()
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)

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
            .environment(\.colorScheme, .dark)
        }
    }

    private var hostKeyAlertTitle: String {
        session.pendingHostKey?.isChangedKey == true ? "Host Key Changed!" : "Unknown Host"
    }

    private func hostKeyAlertMessage(_ challenge: SSHHostKeyChallenge) -> String {
        let address = challenge.port == SavedSSHConnection.defaultPort
            ? challenge.host
            : "\(challenge.host):\(challenge.port)"

        if let previous = challenge.previousFingerprint {
            return """
            The host key for \(address) is different from the one you trusted before. \
            This could mean someone is intercepting the connection, or the server was reinstalled.

            Previous: \(previous)
            New (\(challenge.keyType)): \(challenge.fingerprint)
            """
        }

        return """
        This is the first time connecting to \(address). Verify the fingerprint matches the server before trusting it.

        \(challenge.keyType)
        \(challenge.fingerprint)
        """
    }
}

private struct SnippetSheets: ViewModifier {
    @Binding var isManagingSnippets: Bool
    @Binding var isAddingSnippet: Bool
    @Binding var snippetToEdit: SSHSnippet?
    let onRun: ((SSHSnippet) -> Void)?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isManagingSnippets) {
                NavigationStack {
                    SnippetsListView(onRun: onRun)
                }
            }
            .sheet(isPresented: $isAddingSnippet) {
                NavigationStack {
                    EditSnippetView()
                }
            }
            .sheet(item: $snippetToEdit) { snippet in
                NavigationStack {
                    EditSnippetView(snippetToEdit: snippet)
                }
            }
    }
}

#Preview {
    NavigationStack {
        SSHSessionView(
            session: SSHSession(
                connection: SavedSSHConnection(name: "Home Server", host: "192.168.1.10", username: "joey"),
                password: ""
            )
        )
        .environmentObject(SSHSnippetsStore())
    }
}
