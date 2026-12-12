import SwiftUI

struct AddSSHConnectionView: View {
    @EnvironmentObject private var sshConnectionsStore: SavedSSHConnectionsStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var tester = SSHConnectionTester()

    private let connectionToEdit: SavedSSHConnection?

    @State private var name = ""
    @State private var host = ""
    @State private var port = String(SavedSSHConnection.defaultPort)
    @State private var username = ""
    @State private var password = ""
    @State private var icon = ConnectionIcon.terminalDefault
    @State private var location = ConnectionLocationSetting.automatic
    @State private var isChoosingIcon = false

    @State private var errorMessage = ""

    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case name
        case host
        case port
        case username
        case password
    }

    init(connectionToEdit: SavedSSHConnection? = nil) {
        self.connectionToEdit = connectionToEdit

        if let connection = connectionToEdit {
            _name = State(initialValue: connection.name)
            _host = State(initialValue: connection.host)
            _port = State(initialValue: String(connection.port))
            _username = State(initialValue: connection.username)
            _password = State(initialValue: KeychainService.loadPassword(account: connection.keychainAccount))
            _icon = State(initialValue: connection.displayIcon)
            _location = State(initialValue: connection.location ?? .automatic)
        }
    }

    private var isEditing: Bool {
        connectionToEdit != nil
    }

    var body: some View {
        Form {
            Section("Connection") {
                HStack(spacing: 12) {
                    EditableConnectionIcon(icon: icon) {
                        isChoosingIcon = true
                    }

                    TextField("Label", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .host }
                }

                ConnectionLocationPicker(setting: $location, host: host)
            }

            Section {
                TextField("Host or IP address", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .focused($focusedField, equals: .host)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .port }

                LabeledContent("Port") {
                    TextField("22", text: $port)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .port)
                }

                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .password }

                SecureField("Password", text: $password)
                    .focused($focusedField, equals: .password)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
            } header: {
                Text("SSH Server")
            } footer: {
                Text("Passwords are stored in the iOS Keychain.")
            }

            ConnectionFormButtons(
                isTesting: tester.isTesting,
                canTest: canConnect,
                canSave: canConnect,
                onTest: {
                    focusedField = nil
                    testConnection()
                },
                onSave: {
                    focusedField = nil
                    saveConnection()
                }
            )

            if let result = tester.result {
                Section("Connection Result") {
                    switch result {
                    case .success(let message):
                        Label(message, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .failure(let message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }

            if !errorMessage.isEmpty {
                Section {
                    Label(errorMessage, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationDestination(isPresented: $isChoosingIcon) {
            OSLogoIconPicker(icon: $icon, choices: OSLogo.terminalChoices)
        }
        .connectionFormTitle(isEditing ? "Edit Connection" : "Add Connection", systemImage: "apple.terminal")
        .scrollDismissesKeyboard(.interactively)
        .hostKeyTrustAlert(challenge: tester.pendingHostKey) { trusted in
            tester.resolveHostKey(trusted: trusted)
        }
        .onChange(of: [host, port, username, password]) {
            // A result for different credentials would be misleading.
            tester.clearResult()
        }
        .onDisappear {
            tester.cancel()
        }
        .toolbar {
            // Editing opens in a sheet, which needs its own way out.
            if isEditing {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    }
                }
            }

            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    focusedField = nil
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                }
            }
        }
    }

    private var canConnect: Bool {
        !trimmedHost.isEmpty && !trimmedUsername.isEmpty && parsedPort != nil
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Empty port falls back to 22; anything else must be a valid TCP port.
    private var parsedPort: Int? {
        let trimmed = port.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return SavedSSHConnection.defaultPort
        }
        guard let value = Int(trimmed), (1...65535).contains(value) else {
            return nil
        }
        return value
    }

    private func testConnection() {
        errorMessage = ""
        guard canConnect, let parsedPort else { return }
        tester.test(host: trimmedHost, port: parsedPort, username: trimmedUsername, password: password)
    }

    private func saveConnection() {
        guard !trimmedHost.isEmpty, !trimmedUsername.isEmpty else {
            errorMessage = "Host and username are required."
            return
        }

        guard let parsedPort else {
            errorMessage = "Port must be a number between 1 and 65535."
            return
        }

        let connection = SavedSSHConnection(
            id: connectionToEdit?.id ?? UUID(),
            name: trimmedName.isEmpty ? trimmedHost : trimmedName,
            host: trimmedHost,
            port: parsedPort,
            username: trimmedUsername,
            icon: icon,
            location: location == .automatic ? nil : location
        )

        if isEditing {
            sshConnectionsStore.update(connection, password: password)
        } else {
            sshConnectionsStore.add(connection, password: password)
        }

        dismiss()
    }
}

#Preview {
    NavigationStack {
        AddSSHConnectionView()
            .environmentObject(SavedSSHConnectionsStore())
    }
}
