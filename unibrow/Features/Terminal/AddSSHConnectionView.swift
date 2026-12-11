import SwiftUI

struct AddSSHConnectionView: View {
    @EnvironmentObject private var sshConnectionsStore: SavedSSHConnectionsStore
    @Environment(\.dismiss) private var dismiss

    private let connectionToEdit: SavedSSHConnection?

    @State private var name = ""
    @State private var host = ""
    @State private var port = String(SavedSSHConnection.defaultPort)
    @State private var username = ""
    @State private var password = ""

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
        }
    }

    private var isEditing: Bool {
        connectionToEdit != nil
    }

    var body: some View {
        Form {
            Section("Connection") {
                TextField("Label", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .host }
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

            Section {
                Button {
                    focusedField = nil
                    saveConnection()
                } label: {
                    Label(isEditing ? "Save Changes" : "Save Connection", systemImage: "square.and.arrow.down")
                }
                .disabled(trimmedHost.isEmpty || trimmedUsername.isEmpty || parsedPort == nil)
            }

            if !errorMessage.isEmpty {
                Section {
                    Label(errorMessage, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(isEditing ? "Edit SSH Connection" : "Add SSH Connection")
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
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
            username: trimmedUsername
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
