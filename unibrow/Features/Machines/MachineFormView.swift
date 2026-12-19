import SwiftUI

/// Add or edit a machine: its addresses, SSH, and file sharing (SMB) with its
/// shares. Added from Settings → Machines or the + in Files and Terminal;
/// edited from Settings → Machines or by swiping a row in Files or Terminal.
/// Shown in a sheet.
struct MachineFormView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var sshTester = SSHConnectionTester()

    private let machineToEdit: Machine?

    @State private var name = ""
    /// In the order to try. Always at least one row.
    @State private var addresses = [AddressDraft()]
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
        case name, address(UUID)
        case smbUsername, smbPassword
        case share(UUID), shareLabel(UUID), shareFolder(UUID)
        case sshPort, sshUsername, sshPassword, sshStartFolder
    }

    struct AddressDraft: Identifiable, Equatable {
        var id = UUID()
        var text = ""
        /// Kept in the list but skipped when connecting.
        var isPaused = false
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
            if !machine.allAddresses.isEmpty {
                _addresses = State(initialValue: machine.allAddresses.map {
                    AddressDraft(text: $0, isPaused: machine.isPaused($0))
                })
            }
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
            addressesSection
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
        .onChange(of: cleanedAddresses + [sshPort, sshUsername, sshPassword]) {
            sshTester.clearResult()
        }
        .onChange(of: cleanedAddresses + [smbUsername, smbPassword]) {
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
                    .onSubmit { focusedField = addresses.first.map { .address($0.id) } }
            }

            ConnectionLocationPicker(setting: $location, host: cleanedAddresses.first ?? "")
        } header: {
            Text("Machine")
        }
    }

    /// Where the machine answers, in the order to try: say its home address,
    /// then a Tailscale one for when you're out.
    private var addressesSection: some View {
        Section {
            ForEach($addresses) { $address in
                let index = addresses.firstIndex { $0.id == address.id } ?? 0
                LabeledContent {
                    TextField("Host or IP", text: $address.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .address(address.id))
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .foregroundStyle(address.isPaused ? .secondary : .primary)
                } label: {
                    if addresses.count > 1 {
                        HStack(spacing: 6) {
                            Text("\(index + 1).")
                            if address.isPaused {
                                Text("Paused")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Address")
                    }
                }
                .swipeActions(edge: .leading) {
                    if index > 0 {
                        Button {
                            withAnimation { moveToTop(address.id) }
                        } label: {
                            Label("Move to Top", systemImage: "arrow.up.to.line")
                        }
                        .tint(.accentColor)
                    }
                    if address.isPaused {
                        Button {
                            withAnimation { address.isPaused = false }
                        } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .tint(.green)
                    } else if canPause(address.id) {
                        Button {
                            withAnimation { address.isPaused = true }
                        } label: {
                            Label("Pause", systemImage: "pause.fill")
                        }
                        .tint(.orange)
                    }
                }
                .swipeActions(edge: .trailing) {
                    if addresses.count > 1 {
                        Button(role: .destructive) {
                            withAnimation { addresses.removeAll { $0.id == address.id } }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        // The app-wide accent tint would otherwise turn this green.
                        .tint(.red)
                    }
                }
            }

            Button {
                let draft = AddressDraft()
                withAnimation { addresses.append(draft) }
                focusedField = .address(draft.id)
            } label: {
                Label("Add Address", systemImage: "plus")
            }
        } header: {
            Text(addresses.count > 1 ? "Addresses" : "Address")
        } footer: {
            if addresses.count > 1 {
                Text("Every address is tried at once, and the first in this list that answers is used, so put the one at home first. Swipe right on an address to move it to the top, or to pause it so it's skipped.")
            } else {
                Text("Add a second address, like a Tailscale one, to reach this machine when you're away from home.")
            }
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
                    canTest: !cleanedAddresses.isEmpty && !trimmed(sshUsername).isEmpty && parsedPort != nil,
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

                Toggle("SMB3 Encryption", isOn: $useEncryption)

                testButton(
                    isTesting: isTestingSMB,
                    canTest: !cleanedAddresses.isEmpty && firstShareName != nil,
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
                     ? "Each share is a folder in Files. Share Name is the name the machine shares the folder under, like “Media”. Show As is what Files calls it, if you'd like something else. Path is where the folder is on the machine's own disk, like /Volumes/Media, so Copy To can send files straight between machines. Leave it on Automatic and the app asks the machine over SSH the first time you copy, then remembers it."
                     : "Each share is a folder in Files. Share Name is the name the machine shares the folder under, like “Media”. Show As is what Files calls it, if you'd like something else.")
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
                    TextField("Automatic", text: Binding(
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

    /// The addresses to connect at, as typed, without schemes, blanks,
    /// repeats or paused ones, in order.
    private var cleanedAddresses: [String] {
        ReachableAddress.clean(addresses.filter { !$0.isPaused }.map { cleanAddress($0.text) })
    }

    /// Every address, paused ones included, cleaned the same way.
    private var allCleanedAddresses: [String] {
        ReachableAddress.clean(addresses.map { cleanAddress($0.text) })
    }

    /// The paused addresses, unless the same one is also in the list unpaused.
    private var pausedAddresses: [String] {
        let active = Set(cleanedAddresses.map { $0.lowercased() })
        return ReachableAddress.clean(addresses.filter(\.isPaused).map { cleanAddress($0.text) })
            .filter { !active.contains($0.lowercased()) }
    }

    /// Pausing leaves at least one address on.
    private func canPause(_ id: UUID) -> Bool {
        addresses.contains { $0.id != id && !$0.isPaused && !trimmed($0.text).isEmpty }
    }

    private func cleanAddress(_ text: String) -> String {
        var host = trimmed(text)
        for scheme in ["smb://", "ssh://", "sftp://"] where host.lowercased().hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        while host.hasSuffix("/") {
            host.removeLast()
        }
        return host
    }

    private func moveToTop(_ id: UUID) {
        guard let index = addresses.firstIndex(where: { $0.id == id }) else { return }
        addresses.insert(addresses.remove(at: index), at: 0)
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
        !cleanedAddresses.isEmpty && (smbEnabled || sshEnabled)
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

    /// Opens the first share at each address. With several, says how each
    /// went; ones that don't answer only count if none sign in.
    private func testSMB() {
        guard let share = firstShareName else { return }
        smbResult = nil
        isTestingSMB = true
        let hosts = cleanedAddresses
        let credential = URLCredential(user: trimmed(smbUsername), password: smbPassword, persistence: .forSession)
        let encrypted = useEncryption
        Task {
            // A connection of its own, so a share open in Files isn't disturbed.
            func open(_ host: String) async throws {
                guard let url = URL(string: "smb://\(host)") else { throw SMBStoreError.invalidServerURL }
                let fileSystem = try await SMBFileSystem.connect(
                    serverURL: url,
                    credential: credential,
                    share: share,
                    encrypted: encrypted
                )
                await fileSystem.close()
            }

            if hosts.count <= 1 {
                do {
                    try await open(hosts.first ?? "")
                    smbResult = .success("Connected to “\(share)”.")
                } catch {
                    smbResult = .failure(error.localizedDescription)
                }
            } else {
                let answers = await withTaskGroup(of: (Int, Bool).self) { group in
                    for (index, host) in hosts.enumerated() {
                        group.addTask { (index, await PortProbe.isOpen(host: host, port: MachineStatusStore.smbPort)) }
                    }
                    var answers = [Bool](repeating: false, count: hosts.count)
                    for await (index, isOpen) in group { answers[index] = isOpen }
                    return answers
                }
                var lines: [String] = []
                var opened = 0
                var failed = 0
                for (host, answered) in zip(hosts, answers) {
                    guard answered else {
                        lines.append("\(host): no answer.")
                        continue
                    }
                    do {
                        try await open(host)
                        lines.append("\(host): connected to “\(share)”.")
                        opened += 1
                    } catch {
                        lines.append("\(host): \(error.localizedDescription)")
                        failed += 1
                    }
                }
                let message = lines.joined(separator: "\n")
                smbResult = opened > 0 && failed == 0 ? .success(message) : .failure(message)
            }
            isTestingSMB = false
        }
    }

    private func testSSH() {
        guard let parsedPort else { return }
        sshTester.test(hosts: cleanedAddresses, port: parsedPort, username: trimmed(sshUsername), password: sshPassword)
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

        let resolvedName = trimmed(name).isEmpty ? cleanedAddresses.first ?? "" : trimmed(name)

        let machine = Machine(
            id: machineToEdit?.id ?? UUID(),
            name: resolvedName,
            icon: icon,
            location: location == .automatic ? nil : location,
            addresses: allCleanedAddresses,
            pausedAddresses: pausedAddresses,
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
