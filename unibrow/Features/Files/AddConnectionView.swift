import SwiftUI

struct AddConnectionView: View {
    @EnvironmentObject private var savedConnectionsStore: SavedConnectionsStore
    @EnvironmentObject private var smbStore: SMBStore
    @Environment(\.dismiss) private var dismiss

    private let connectionToEdit: SavedConnection?
    private let originalKeychainAccount: String?

    @State private var name = ""
    @State private var host = ""
    @State private var share = ""
    @State private var username = ""
    @State private var password = ""
    @State private var useEncryption = false
    @State private var icon = ConnectionIcon.filesDefault
    @State private var location = ConnectionLocationSetting.automatic
    @State private var isChoosingIcon = false

    @State private var resultMessage = ""
    @State private var resultIsError = false

    @FocusState private var focusedField: Field?

    init(connectionToEdit: SavedConnection? = nil) {
        self.connectionToEdit = connectionToEdit

        if let connection = connectionToEdit {
            let account = "\(connection.host)|\(connection.share)|\(connection.username)"
            originalKeychainAccount = account
            _name = State(initialValue: connection.name)
            _host = State(initialValue: connection.host)
            _share = State(initialValue: connection.share)
            _username = State(initialValue: connection.username)
            _password = State(initialValue: KeychainService.loadPassword(account: account))
            _useEncryption = State(initialValue: connection.useEncryption)
            _icon = State(initialValue: connection.displayIcon)
            _location = State(initialValue: connection.location ?? .automatic)
        } else {
            originalKeychainAccount = nil
        }
    }

    private var isEditing: Bool {
        connectionToEdit != nil
    }

    private var canConnect: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum Field: Hashable {
        case name
        case host
        case share
        case username
        case password
    }

    var body: some View {
        Form {
            Section("Connection") {
                HStack(spacing: 12) {
                    EditableConnectionIcon(icon: icon) {
                        isChoosingIcon = true
                    }

                    TextField("Connection Name", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .host }
                }

                ConnectionLocationPicker(setting: $location, host: host)
            }

            Section("SMB Server") {
                TextField("Host or IP address", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .focused($focusedField, equals: .host)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .share }

                TextField("Share name", text: $share)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .share)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .username }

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

                Toggle("Use SMB3 Encryption", isOn: $useEncryption)
            }

            ConnectionFormButtons(
                isTesting: smbStore.isLoading,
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

            if !resultMessage.isEmpty {
                Section("Connection Result") {
                    Label(
                        resultMessage,
                        systemImage: resultIsError ? "xmark.circle.fill" : "checkmark.circle.fill"
                    )
                    .foregroundStyle(resultIsError ? .red : .green)
                }
            }
        }
        .navigationDestination(isPresented: $isChoosingIcon) {
            OSLogoIconPicker(icon: $icon, choices: OSLogo.filesChoices)
        }
        .connectionFormTitle(isEditing ? "Edit Connection" : "Add Connection", systemImage: "folder.fill")
        .scrollDismissesKeyboard(.interactively)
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

    private var keychainAccount: String {
        "\(trimmedHost)|\(trimmedShare)|\(trimmedUsername)"
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedShare: String {
        share.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedConnectionName: String {
        if !trimmedName.isEmpty {
            return trimmedName
        }

        if trimmedHost.isEmpty {
            return ""
        }

        if trimmedShare.isEmpty {
            return trimmedHost
        }

        return "\(trimmedHost)/\(trimmedShare)"
    }

    private func saveConnection() {
        guard !trimmedHost.isEmpty, !trimmedShare.isEmpty else {
            resultMessage = "Host and share are required."
            resultIsError = true
            return
        }

        let connection = SavedConnection(
            id: connectionToEdit?.id ?? UUID(),
            name: resolvedConnectionName,
            host: trimmedHost,
            share: trimmedShare,
            username: trimmedUsername,
            password: "",
            useEncryption: useEncryption,
            icon: icon,
            location: location == .automatic ? nil : location
        )

        if let originalKeychainAccount, originalKeychainAccount != keychainAccount {
            KeychainService.deletePassword(account: originalKeychainAccount)
        }

        KeychainService.savePassword(password, account: keychainAccount)

        if isEditing {
            savedConnectionsStore.update(connection)
        } else {
            savedConnectionsStore.add(connection)
        }

        dismiss()
    }

    private func testConnection() {
        resultMessage = ""

        let connection = SMBConnection(
            host: trimmedHost,
            share: trimmedShare,
            username: trimmedUsername,
            password: password,
            useEncryption: useEncryption
        )

        Task {
            do {
                try await smbStore.connect(connection)
                KeychainService.savePassword(password, account: keychainAccount)

                await MainActor.run {
                    resultMessage = "Connected successfully. Credentials saved securely."
                    resultIsError = false
                }
            } catch {
                await MainActor.run {
                    resultMessage = error.localizedDescription
                    resultIsError = true
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        AddConnectionView()
            .environmentObject(SMBStore())
            .environmentObject(SavedConnectionsStore())
    }
}
