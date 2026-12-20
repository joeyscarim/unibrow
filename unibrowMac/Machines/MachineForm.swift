import SwiftUI

/// Add or edit a machine on the Mac: its addresses, file sharing (SMB) with
/// its shares, and SSH (which gives SFTP and the terminal).
///
/// The iPhone's form has more (icon, pausing an address). Whatever this one
/// doesn't show is kept as it was when editing.
struct MachineForm: View {
    @EnvironmentObject private var machines: MachinesStore
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    private let editing: Machine?

    @State private var name: String
    /// One address a line, in the order to try.
    @State private var addresses: String

    @State private var smbEnabled: Bool
    @State private var smbUsername: String
    @State private var smbPassword = ""
    @State private var useEncryption: Bool
    /// One share a line.
    @State private var shares: String

    @State private var sshEnabled: Bool
    @State private var sshPort: String
    @State private var sshUsername: String
    @State private var sshPassword = ""
    @State private var sshStartFolder: String
    @State private var sshUseInFiles: Bool
    @State private var sshUseInTerminal: Bool
    /// The machine's own terminal theme, or nil to use the one in Settings.
    @State private var sshTerminalTheme: AppTheme?

    /// Passwords as loaded, so saving only writes the ones that changed.
    @State private var loadedPasswords: (smb: String, ssh: String)?
    @State private var errorMessage = ""

    init(machine: Machine? = nil) {
        editing = machine
        _name = State(initialValue: machine?.name ?? "")
        _addresses = State(initialValue: (machine?.addresses ?? []).joined(separator: "\n"))
        _smbEnabled = State(initialValue: machine?.smb != nil)
        _smbUsername = State(initialValue: machine?.smb?.username ?? "")
        _useEncryption = State(initialValue: machine?.smb?.useEncryption ?? false)
        _shares = State(initialValue: (machine?.smb?.shares ?? []).map(\.name).joined(separator: "\n"))
        _sshEnabled = State(initialValue: machine?.ssh != nil)
        _sshPort = State(initialValue: String(machine?.ssh?.port ?? SSHService.defaultPort))
        _sshUsername = State(initialValue: machine?.ssh?.username ?? "")
        _sshStartFolder = State(initialValue: machine?.ssh?.startFolder ?? "")
        _sshUseInFiles = State(initialValue: machine?.ssh?.useInFiles ?? true)
        _sshUseInTerminal = State(initialValue: machine?.ssh?.useInTerminal ?? true)
        _sshTerminalTheme = State(initialValue: machine?.ssh?.terminalTheme.flatMap(AppTheme.init(rawValue:)))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Shown in the sidebar"))
                    TextField("Addresses", text: $addresses, prompt: Text("nas.local"), axis: .vertical)
                        .lineLimit(1...4)
                } footer: {
                    Text("A hostname or IP address. With more than one, put each on its own line: the first that answers is used.")
                }

                Section {
                    Toggle("File Sharing (SMB)", isOn: $smbEnabled)
                    if smbEnabled {
                        TextField("Username", text: $smbUsername)
                        SecureField("Password", text: $smbPassword)
                        TextField("Shares", text: $shares, prompt: Text("media"), axis: .vertical)
                            .lineLimit(1...6)
                        Toggle("Encrypt the connection", isOn: $useEncryption)
                    }
                } footer: {
                    if smbEnabled {
                        Text("The name of each shared folder, one a line.")
                    }
                }

                Section {
                    Toggle("SSH (SFTP and Terminal)", isOn: $sshEnabled)
                    if sshEnabled {
                        TextField("Username", text: $sshUsername)
                        SecureField("Password", text: $sshPassword)
                        TextField("Port", text: $sshPort, prompt: Text("22"))
                        TextField("Start Folder", text: $sshStartFolder, prompt: Text("Home folder"))
                        Toggle("Browse its files", isOn: $sshUseInFiles)
                        Toggle("Open terminals", isOn: $sshUseInTerminal)
                        if sshUseInTerminal {
                            Picker("Terminal Theme", selection: $sshTerminalTheme) {
                                Text("The One in Settings").tag(AppTheme?.none)
                                Divider()
                                ForEach(AppTheme.allCases) { theme in
                                    Text(theme.name).tag(AppTheme?.some(theme))
                                }
                            }
                        }
                    }
                } footer: {
                    if sshEnabled {
                        Text("Passwords are kept in your Keychain. Signing in with an SSH key isn't supported yet.")
                    }
                }

                if !errorMessage.isEmpty {
                    Section {
                        Label(errorMessage, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(12)
        }
        .frame(width: 480, height: 600)
        .onAppear(perform: loadPasswords)
    }

    // MARK: - Reading the fields

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map(trimmed).filter { !$0.isEmpty }
    }

    /// The addresses as typed, without schemes, blanks or repeats, in order.
    private var cleanedAddresses: [String] {
        ReachableAddress.clean(lines(addresses).map { line in
            var host = line
            for scheme in ["smb://", "ssh://", "sftp://"] where host.lowercased().hasPrefix(scheme) {
                host.removeFirst(scheme.count)
            }
            while host.hasSuffix("/") { host.removeLast() }
            return host
        })
    }

    /// Empty falls back to 22; anything else must be a valid TCP port.
    private var parsedPort: Int? {
        let value = trimmed(sshPort)
        if value.isEmpty { return SSHService.defaultPort }
        guard let port = Int(value), (1...65535).contains(port) else { return nil }
        return port
    }

    private var canSave: Bool {
        !cleanedAddresses.isEmpty && (smbEnabled || sshEnabled)
    }

    // MARK: - Saving

    private func loadPasswords() {
        guard loadedPasswords == nil else { return }
        guard let editing else {
            loadedPasswords = ("", "")
            return
        }
        let smb = editing.smb == nil ? "" : machines.password(for: editing, kind: .smb)
        let ssh = editing.ssh == nil ? "" : machines.password(for: editing, kind: .ssh)
        smbPassword = smb
        sshPassword = ssh
        loadedPasswords = (smb, ssh)
    }

    private func save() {
        errorMessage = ""

        var smb: SMBService?
        if smbEnabled {
            // A share keeps its ID (and label, and folder) when its name is
            // still in the list, so favorites that point at it still do.
            var existing = editing?.smb?.shares ?? []
            let shareList = lines(shares).map { name -> SMBShare in
                if let index = existing.firstIndex(where: { $0.name == name }) {
                    return existing.remove(at: index)
                }
                return SMBShare(name: name)
            }
            guard !shareList.isEmpty else {
                errorMessage = "Add at least one share, or turn File Sharing off."
                return
            }
            smb = SMBService(
                username: trimmed(smbUsername),
                useEncryption: useEncryption,
                shares: shareList,
                legacyPasswordAccount: editing?.smb?.legacyPasswordAccount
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
                legacyPasswordAccount: editing?.ssh?.legacyPasswordAccount
            )
        }

        // Addresses paused on the iPhone stay in the list, still paused.
        let active = cleanedAddresses
        let paused = (editing?.pausedAddresses ?? []).filter { address in
            !active.contains { $0.lowercased() == address.lowercased() }
        }

        let machine = Machine(
            id: editing?.id ?? UUID(),
            name: trimmed(name).isEmpty ? active.first ?? "" : trimmed(name),
            icon: editing?.icon,
            location: editing?.location,
            addresses: active + paused,
            pausedAddresses: paused,
            smb: smb,
            ssh: ssh,
            showSharesInFiles: editing?.showSharesInFiles ?? true
        )

        if editing == nil {
            machines.add(machine)
        } else {
            machines.update(machine)
        }

        let loaded = loadedPasswords ?? ("", "")
        if smb != nil, smbPassword != loaded.smb {
            app.savePassword(smbPassword, for: machine, kind: .smb)
        }
        if ssh != nil, sshPassword != loaded.ssh {
            app.savePassword(sshPassword, for: machine, kind: .ssh)
        }
        dismiss()
    }
}
