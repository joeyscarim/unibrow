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
            servicesSection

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
            keyboardDoneButton
        }
    }

    /// Hides the keyboard, above it.
    private var keyboardDoneButton: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button {
                focusedField = nil
            } label: {
                Image(systemName: "checkmark.circle.fill")
            }
        }
    }

    // MARK: Sections
    //
    // The machine itself, then a row for each service that opens its own
    // page. On a service's page: a switch on its own, then small sections for
    // what it needs, each with a header: its login (with Test Connection),
    // then where it's used. Fields have labels on the left, like Settings.

    private var servicesSection: some View {
        Section {
            NavigationLink {
                servicePage(title: "SSH") { sshSection }
                    .hostKeyTrustAlert(challenge: sshTester.pendingHostKey) { trusted in
                        sshTester.resolveHostKey(trusted: trusted)
                    }
            } label: {
                LabeledContent {
                    Text(sshEnabled ? "On" : "Off")
                } label: {
                    Label("SSH", systemImage: "lock.shield")
                }
            }

            NavigationLink {
                servicePage(title: "File Sharing") { smbSection }
            } label: {
                LabeledContent {
                    Text(smbEnabled ? "On" : "Off")
                } label: {
                    Label("File Sharing (SMB)", systemImage: "folder")
                }
            }
        } header: {
            Text("Services")
        } footer: {
            if !sshEnabled && !smbEnabled {
                Text("Turn on SSH, file sharing or both.")
            }
        }
    }

    /// A service's page, pushed from the form. Its fields edit the form's
    /// values; Save is back on the form.
    private func servicePage<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        Form {
            content()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar { keyboardDoneButton }
    }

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

            LabeledContent("Address") {
                TextField("Host or IP", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .host)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
            }

            ConnectionLocationPicker(setting: $location, host: host)
        } header: {
            Text("Machine")
        }
    }

    @ViewBuilder
    private var sshSection: some View {
        Section {
            Toggle(isOn: $sshEnabled.animation()) {
                Label("SSH", systemImage: "lock.shield")
            }
        } footer: {
            Text("For the terminal, browsing files over SFTP, and copying files to this machine.")
        }

        if sshEnabled {
            Section {
                loginFields(
                    username: $sshUsername,
                    password: $sshPassword,
                    usernameField: .sshUsername,
                    passwordField: .sshPassword
                )

                LabeledContent("Port") {
                    TextField("22", text: $sshPort)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .sshPort)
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
            } header: {
                Text("Login")
            } footer: {
                Text("Passwords are stored in the iOS Keychain.")
            }

            Section {
                Toggle(isOn: $sshUseInTerminal.animation()) {
                    Label("Show in Terminal", systemImage: "apple.terminal")
                }

                if sshUseInTerminal {
                    NavigationLink {
                        TerminalThemePicker(selection: $sshTerminalTheme)
                    } label: {
                        LabeledContent {
                            Text(sshTerminalTheme?.name ?? "Same as App")
                        } label: {
                            Label("Theme", systemImage: "paintpalette")
                        }
                    }
                }
            } header: {
                Text("Terminal")
            }

            Section {
                Toggle(isOn: $sshUseInFiles.animation()) {
                    Label("Show in Files", systemImage: "folder")
                }

                if sshUseInFiles {
                    LabeledContent {
                        TextField("Home folder", text: $sshStartFolder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .sshStartFolder)
                    } label: {
                        Label("Start In", systemImage: "arrow.turn.down.right")
                    }
                }
            } header: {
                Text("Files (SFTP)")
            } footer: {
                if sshUseInFiles {
                    Text("Files opens your home folder unless you enter another, like /mnt/media or ~/Movies.")
                }
            }
        }
    }

    @ViewBuilder
    private var smbSection: some View {
        Section {
            Toggle(isOn: $smbEnabled.animation()) {
                Label("File Sharing (SMB)", systemImage: "folder.fill")
            }
        } footer: {
            Text("For browsing the folders this machine shares, like a Mac's or a NAS's shared folders.")
        }

        if smbEnabled {
            Section {
                loginFields(
                    username: $smbUsername,
                    password: $smbPassword,
                    usernameField: .smbUsername,
                    passwordField: .smbPassword
                )

                if sshEnabled, !trimmed(sshUsername).isEmpty,
                   smbUsername != sshUsername || smbPassword != sshPassword {
                    Button("Use the SSH Login") {
                        smbUsername = sshUsername
                        smbPassword = sshPassword
                    }
                }

                Toggle("SMB3 Encryption", isOn: $useEncryption)

                testButton(
                    isTesting: isTestingSMB,
                    canTest: !trimmedHost.isEmpty && firstShareName != nil,
                    result: smbResult,
                    action: testSMB
                )
            } header: {
                Text("Login")
            } footer: {
                Text("Passwords are stored in the iOS Keychain. Test Connection opens the first share.")
            }

            Section {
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

                if offersSharesSwitch {
                    Toggle("Show Shares in Files", isOn: $showSharesInFiles)
                }
            } header: {
                Text("Shares")
            } footer: {
                Text(sshEnabled
                     ? "Each share is a place in Files. Share Name is the name the machine shares the folder under, like “Media”. Show As is what Files calls it, if you'd like something else. Path is where the folder is on the machine's own disk, like /Volumes/Media, so Copy To can send files straight between machines. Leave it empty and it's looked up over SSH the first time you copy."
                     : "Each share is a place in Files. Share Name is the name the machine shares the folder under, like “Media”. Show As is what Files calls it, if you'd like something else.")
            }
        }
    }

    /// Username and password rows, labeled on the left.
    @ViewBuilder
    private func loginFields(
        username: Binding<String>,
        password: Binding<String>,
        usernameField: Field,
        passwordField: Field
    ) -> some View {
        LabeledContent("Username") {
            TextField("Required", text: username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: usernameField)
                .submitLabel(.next)
                .onSubmit { focusedField = passwordField }
        }

        LabeledContent("Password") {
            SecureField("", text: password)
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: passwordField)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }
        }
    }

    /// One share: its name on the machine, what Files calls it, and (with
    /// SSH) where it is on the machine's disk. Each is labeled, like the login
    /// rows; there are no lines between them, so the list's lines mark where
    /// one share ends and the next begins.
    private func shareRow(_ share: Binding<ShareDraft>) -> some View {
        let id = share.wrappedValue.id
        let name = share.wrappedValue.name.trimmingCharacters(in: .whitespaces)
        return VStack(spacing: 14) {
            LabeledContent("Share Name") {
                TextField("Required", text: share.name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .share(id))
            }
            LabeledContent("Show As") {
                TextField(name.isEmpty ? "Optional" : name, text: share.label)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .shareLabel(id))
            }
            // Where the share is on disk, so this machine can send its files
            // straight to another one over SSH.
            if sshEnabled {
                LabeledContent("Path") {
                    TextField("Looked up over SSH", text: Binding(
                        get: { share.wrappedValue.localPath ?? "" },
                        set: { share.wrappedValue.localPath = $0.isEmpty ? nil : $0 }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .shareFolder(id))
                }
            }
        }
        .padding(.vertical, 6)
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
