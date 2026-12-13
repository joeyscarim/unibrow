import SwiftUI

/// Add or edit a machine: its address, SSH, and file sharing (SMB) with its
/// shares. Added from Settings → Machines or the + in Files and Terminal;
/// edited from Settings → Machines or by swiping a row in Files or Terminal.
/// Shown in a sheet.
struct MachineFormView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var sshTester = SSHConnectionTester()

    private let machineToEdit: Machine?

    @State private var name = ""
    @State private var host = ""
    @State private var icon: ConnectionIcon?
    @State private var location = ConnectionLocationSetting.automatic
    @State private var isChoosingIcon = false

    @State private var smbEnabled = false
    @State private var smbUsername = ""
    @State private var smbPassword = ""
    @State private var useEncryption = false
    @State private var shares: [ShareDraft] = []
    @State private var isTestingSMB = false
    @State private var smbResult: TestResult?

    @State private var sshEnabled = false
    @State private var sshPort = String(SSHService.defaultPort)
    @State private var sshUsername = ""
    @State private var sshPassword = ""
    @State private var sshStartFolder = ""

    @State private var sshUseInTerminal = true
    @State private var sshUseInFiles = true
    @State private var sshTerminalTheme: AppTheme?

    @State private var showSharesInFiles = true
    /// Only machines hidden from Files by an older build get a switch for
    /// their shares; otherwise turning SMB on is what puts them in Files.
    private let offersSharesSwitch: Bool

    /// Passwords as loaded, so saving only writes the ones that changed.
    @State private var loadedPasswords: (smb: String, ssh: String)?
    @State private var errorMessage = ""
    @State private var confirmingDelete = false

    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case name, host
        case smbUsername, smbPassword
        case share(UUID), shareLabel(UUID), shareFolder(UUID)
        case sshPort, sshUsername, sshPassword, sshStartFolder
    }

    struct ShareDraft: Identifiable, Equatable {
        let id: UUID
        var name: String
        var label: String
        var localPath: String?
    }

    enum TestResult: Equatable {
        case success(String)
        case failure(String)
    }

    init(machine: Machine? = nil) {
        machineToEdit = machine
        offersSharesSwitch = machine?.showSharesInFiles == false
        var initialShares: [ShareDraft] = []
        if let machine {
            _name = State(initialValue: machine.name)
            _host = State(initialValue: machine.host)
            _icon = State(initialValue: machine.icon)
            _location = State(initialValue: machine.locationSetting)
            _showSharesInFiles = State(initialValue: machine.showSharesInFiles)
            if let smb = machine.smb {
                _smbEnabled = State(initialValue: true)
                _smbUsername = State(initialValue: smb.username)
                _useEncryption = State(initialValue: smb.useEncryption)
                initialShares = smb.shares.map {
                    ShareDraft(id: $0.id, name: $0.name, label: $0.label ?? "", localPath: $0.localPath)
                }
            }
            if let ssh = machine.ssh {
                _sshEnabled = State(initialValue: true)
                _sshPort = State(initialValue: String(ssh.port))
                _sshUsername = State(initialValue: ssh.username)
                _sshStartFolder = State(initialValue: ssh.startFolder ?? "")
                _sshUseInTerminal = State(initialValue: ssh.useInTerminal)
                _sshUseInFiles = State(initialValue: ssh.useInFiles)
                _sshTerminalTheme = State(initialValue: ssh.terminalTheme.flatMap(AppTheme.init(rawValue:)))
            }
        }
        if initialShares.isEmpty {
            initialShares = [ShareDraft(id: UUID(), name: "", label: "")]
        }
        _shares = State(initialValue: initialShares)
    }

    private var isEditing: Bool {
        machineToEdit != nil
    }

    var body: some View {
        Form {
            machineSection
            sshSection
            smbSection

            if !errorMessage.isEmpty {
                Section {
                    Label(errorMessage, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }

            if let machineToEdit {
                Section {
                    Button("Delete Machine", role: .destructive) {
                        confirmingDelete = true
                    }
                    .confirmationDialog(
                        "Delete “\(machineToEdit.name)”?",
                        isPresented: $confirmingDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Delete Machine", role: .destructive) {
                            machinesStore.delete(machineToEdit)
                            dismiss()
                        }
                    } message: {
                        Text("Its saved passwords are removed too.")
                    }
                }
            }
        }
        .navigationTitle(isEditing ? "Edit Machine" : "Add Machine")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $isChoosingIcon) {
            OSLogoIconPicker(
                icon: Binding(get: { displayIcon }, set: { icon = $0 }),
                choices: [displayIcon == .terminalDefault ? .terminal : .folder, .apple, .linux, .bazzite]
            )
        }
        .scrollDismissesKeyboard(.interactively)
        .hostKeyTrustAlert(challenge: sshTester.pendingHostKey) { trusted in
            sshTester.resolveHostKey(trusted: trusted)
        }
        .onAppear(perform: loadPasswords)
        .onChange(of: [host, sshPort, sshUsername, sshPassword]) {
            sshTester.clearResult()
        }
        .onChange(of: [host, smbUsername, smbPassword]) {
            smbResult = nil
        }
        .onDisappear {
            sshTester.cancel()
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(role: .cancel) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    focusedField = nil
                    save()
                }
                .disabled(!canSave)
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

    // MARK: Sections

    private var machineSection: some View {
        Section {
            HStack(spacing: 12) {
                EditableConnectionIcon(icon: displayIcon) {
                    isChoosingIcon = true
                }

                TextField("Name", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .host }
            }

            TextField("Host or IP address", text: $host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($focusedField, equals: .host)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }

            ConnectionLocationPicker(setting: $location, host: host)
        } header: {
            Text("Machine")
        } footer: {
            Text("Passwords are stored in the iOS Keychain.")
        }
    }

    private var smbSection: some View {
        Section {
            Toggle(isOn: $smbEnabled.animation()) {
                Label("File Sharing (SMB)", systemImage: "folder.fill")
            }

            if smbEnabled {
                TextField("Username", text: $smbUsername)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .smbUsername)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .smbPassword }

                SecureField("Password", text: $smbPassword)
                    .focused($focusedField, equals: .smbPassword)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }

                if sshEnabled, !trimmed(sshUsername).isEmpty,
                   smbUsername != sshUsername || smbPassword != sshPassword {
                    Button("Use the SSH Login") {
                        smbUsername = sshUsername
                        smbPassword = sshPassword
                    }
                }

                Toggle("Use SMB3 Encryption", isOn: $useEncryption)

                if offersSharesSwitch {
                    Toggle("Show Shares in Files", isOn: $showSharesInFiles)
                }

                ForEach($shares) { $share in
                    shareRow($share)
                }
                .onDelete { offsets in
                    shares.remove(atOffsets: offsets)
                }

                Button {
                    let draft = ShareDraft(id: UUID(), name: "", label: "")
                    shares.append(draft)
                    focusedField = .share(draft.id)
                } label: {
                    Label("Add Share", systemImage: "plus")
                }

                testButton(
                    isTesting: isTestingSMB,
                    canTest: !trimmedHost.isEmpty && firstShareName != nil,
                    result: smbResult,
                    action: testSMB
                )
            }
        } header: {
            Text("File Sharing")
        } footer: {
            if smbEnabled {
                Text(sshEnabled
                     ? "A share is a folder the computer shares, like “Media” or your user folder. Each appears as a place in Files. With SSH on, this machine copies files from a share straight to other machines; the share's folder on this machine is found the first time, or type it in."
                     : "A share is a folder the computer shares, like “Media” or your user folder. Each appears as a place in Files.")
            }
        }
    }

    private func shareRow(_ share: Binding<ShareDraft>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Share name", text: share.name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .share(share.wrappedValue.id))
            TextField("Label (optional)", text: share.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .shareLabel(share.wrappedValue.id))
            // Where the share is on disk, so this machine can send its files
            // straight to another one over SSH.
            if sshEnabled {
                TextField("Folder on this machine (found automatically)", text: Binding(
                    get: { share.wrappedValue.localPath ?? "" },
                    set: { share.wrappedValue.localPath = $0.isEmpty ? nil : $0 }
                ))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .shareFolder(share.wrappedValue.id))
            }
        }
        .padding(.vertical, 2)
    }

    private var sshSection: some View {
        Section {
            Toggle(isOn: $sshEnabled.animation()) {
                Label("SSH", systemImage: "lock.shield")
            }

            if sshEnabled {
                LabeledContent("Port") {
                    TextField("22", text: $sshPort)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .sshPort)
                }

                TextField("Username", text: $sshUsername)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .sshUsername)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .sshPassword }

                SecureField("Password", text: $sshPassword)
                    .focused($focusedField, equals: .sshPassword)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }

                Toggle(isOn: $sshUseInTerminal.animation()) {
                    Label("Use in Terminal", systemImage: "apple.terminal")
                }

                if sshUseInTerminal {
                    NavigationLink {
                        TerminalThemePicker(selection: $sshTerminalTheme)
                    } label: {
                        LabeledContent {
                            Text(sshTerminalTheme?.name ?? "Same as App")
                        } label: {
                            Label("Terminal Theme", systemImage: "paintpalette")
                        }
                    }
                }

                Toggle(isOn: $sshUseInFiles.animation()) {
                    Label("Use in Files (SFTP)", systemImage: "folder")
                }

                if sshUseInFiles {
                    LabeledContent("Files Start In") {
                        TextField("Home folder", text: $sshStartFolder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .sshStartFolder)
                    }
                }

                if smbEnabled, !trimmed(smbUsername).isEmpty, trimmed(sshUsername).isEmpty {
                    Button("Use the File Sharing Login") {
                        sshUsername = smbUsername
                        sshPassword = smbPassword
                    }
                }

                testButton(
                    isTesting: sshTester.isTesting,
                    canTest: !trimmedHost.isEmpty && !trimmed(sshUsername).isEmpty && parsedPort != nil,
                    result: sshTester.result.map {
                        switch $0 {
                        case .success(let message): .success(message)
                        case .failure(let message): .failure(message)
                        }
                    },
                    action: testSSH
                )
            }
        } header: {
            Text("SSH")
        } footer: {
            if sshEnabled {
                Text(sshUseInFiles
                    ? "Files opens your home folder over SFTP unless you enter another, like /mnt/media or ~/Movies. Copy To can copy files to any machine with SSH."
                    : "Copy To can copy files to any machine with SSH.")
            }
        }
    }

    private func testButton(isTesting: Bool, canTest: Bool, result: TestResult?, action: @escaping () -> Void) -> some View {
        Group {
            Button {
                focusedField = nil
                action()
            } label: {
                HStack {
                    Label(isTesting ? "Connecting..." : "Test Connection", systemImage: "bolt.horizontal")
                    Spacer()
                    if isTesting {
                        ProgressView()
                    }
                }
            }
            .disabled(isTesting || !canTest)

            if let result {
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
    }

    // MARK: Values

    private var displayIcon: ConnectionIcon {
        icon ?? (sshEnabled && !smbEnabled ? .terminalDefault : .filesDefault)
    }

    private func trimmed(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedHost: String {
        var host = trimmed(host)
        for scheme in ["smb://", "ssh://", "sftp://"] where host.lowercased().hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        while host.hasSuffix("/") {
            host.removeLast()
        }
        return host
    }

    private var firstShareName: String? {
        shares.map { trimmed($0.name) }.first { !$0.isEmpty }
    }

    /// Empty port falls back to 22; anything else must be a valid TCP port.
    private var parsedPort: Int? {
        let value = trimmed(sshPort)
        if value.isEmpty {
            return SSHService.defaultPort
        }
        guard let port = Int(value), (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private var canSave: Bool {
        !trimmedHost.isEmpty && (smbEnabled || sshEnabled)
    }

    // MARK: Actions

    private func loadPasswords() {
        guard loadedPasswords == nil else { return }
        guard let machineToEdit else {
            loadedPasswords = ("", "")
            return
        }
        let smb = machineToEdit.smb == nil ? "" : machinesStore.password(for: machineToEdit, kind: .smb)
        let ssh = machineToEdit.ssh == nil ? "" : machinesStore.password(for: machineToEdit, kind: .ssh)
        smbPassword = smb
        sshPassword = ssh
        loadedPasswords = (smb, ssh)
    }

    private func testSMB() {
        guard let share = firstShareName else { return }
        smbResult = nil
        isTestingSMB = true
        let host = trimmedHost
        let credential = URLCredential(user: trimmed(smbUsername), password: smbPassword, persistence: .forSession)
        let encrypted = useEncryption
        Task {
            do {
                // A connection of its own, so a share open in Files isn't disturbed.
                guard let url = URL(string: "smb://\(host)") else { throw SMBStoreError.invalidServerURL }
                let fileSystem = try await SMBFileSystem.connect(
                    serverURL: url,
                    credential: credential,
                    share: share,
                    encrypted: encrypted
                )
                await fileSystem.close()
                smbResult = .success("Connected to “\(share)”.")
            } catch {
                smbResult = .failure(error.localizedDescription)
            }
            isTestingSMB = false
        }
    }

    private func testSSH() {
        guard let parsedPort else { return }
        sshTester.test(host: trimmedHost, port: parsedPort, username: trimmed(sshUsername), password: sshPassword)
    }

    private func save() {
        errorMessage = ""

        var smb: SMBService?
        if smbEnabled {
            let shareList = shares.compactMap { draft -> SMBShare? in
                let name = trimmed(draft.name)
                guard !name.isEmpty else { return nil }
                let label = trimmed(draft.label)
                let folder = trimmed(draft.localPath ?? "")
                return SMBShare(
                    id: draft.id,
                    name: name,
                    label: label.isEmpty ? nil : label,
                    localPath: folder.isEmpty ? nil : folder
                )
            }
            guard !shareList.isEmpty else {
                errorMessage = "Add at least one share, or turn File Sharing off."
                return
            }
            smb = SMBService(
                username: trimmed(smbUsername),
                useEncryption: useEncryption,
                shares: shareList,
                legacyPasswordAccount: machineToEdit?.smb?.legacyPasswordAccount
            )
        }

        var ssh: SSHService?
        if sshEnabled {
            guard !trimmed(sshUsername).isEmpty else {
                errorMessage = "Enter the SSH username, or turn SSH off."
                return
            }
            guard let parsedPort else {
                errorMessage = "Port must be a number between 1 and 65535."
                return
            }
            ssh = SSHService(
                port: parsedPort,
                username: trimmed(sshUsername),
                useInTerminal: sshUseInTerminal,
                useInFiles: sshUseInFiles,
                terminalTheme: sshTerminalTheme?.rawValue,
                startFolder: trimmed(sshStartFolder).isEmpty ? nil : trimmed(sshStartFolder),
                legacyPasswordAccount: machineToEdit?.ssh?.legacyPasswordAccount
            )
        }

        let resolvedName = trimmed(name).isEmpty ? trimmedHost : trimmed(name)
        var addresses = machineToEdit?.addresses ?? []
        if addresses.isEmpty {
            addresses = [trimmedHost]
        } else {
            addresses[0] = trimmedHost
        }

        let machine = Machine(
            id: machineToEdit?.id ?? UUID(),
            name: resolvedName,
            icon: icon,
            location: location == .automatic ? nil : location,
            addresses: addresses,
            smb: smb,
            ssh: ssh,
            showSharesInFiles: showSharesInFiles
        )

        if isEditing {
            machinesStore.update(machine)
        } else {
            machinesStore.add(machine)
        }

        let loaded = loadedPasswords ?? ("", "")
        if smb != nil, smbPassword != loaded.smb {
            machinesStore.setPassword(smbPassword, for: machine, kind: .smb)
        }
        if ssh != nil, sshPassword != loaded.ssh {
            machinesStore.setPassword(sshPassword, for: machine, kind: .ssh)
        }

        dismiss()
    }
}
