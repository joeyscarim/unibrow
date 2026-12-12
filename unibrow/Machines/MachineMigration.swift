import Foundation

/// Turns the old separate Files (SMB) and Terminal (SSH) connections into
/// machines, matching them up by address.
///
/// - Files connections with the same address and username become one machine
///   with several shares.
/// - A Terminal connection joins the machine with the same address, if that
///   machine doesn't have SSH yet. Otherwise it becomes its own machine.
///
/// This only works out the machines. `MachinesStore.migrateIfNeeded` copies
/// the passwords and saves.
enum MachineMigration {
    static func machines(
        smb: [SavedConnection],
        ssh: [SavedSSHConnection],
        password: (String) -> String?
    ) -> [Machine] {
        var drafts: [Draft] = []

        for connection in smb {
            let host = normalizedHost(connection.host)
            let username = connection.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let account = legacySMBAccount(connection)
            let connectionPassword = password(account) ?? nonEmpty(connection.password)

            // Same address and login: another share on the same machine. Two
            // different saved passwords for one login means one is out of
            // date, so keep those apart rather than guess.
            if let index = drafts.firstIndex(where: { draft in
                guard let smb = draft.smb else { return false }
                return draft.host == host && smb.username == username
                    && (draft.smbPassword == nil || connectionPassword == nil || draft.smbPassword == connectionPassword)
            }) {
                drafts[index].smbConnections.append(connection)
                if connection.useEncryption {
                    drafts[index].smb?.useEncryption = true
                }
                if drafts[index].smbPassword == nil, connectionPassword != nil {
                    drafts[index].smbPassword = connectionPassword
                    drafts[index].smb?.legacyPasswordAccount = account
                }
                drafts[index].icon = drafts[index].icon ?? connection.icon
                drafts[index].location = drafts[index].location ?? connection.location
            } else {
                drafts.append(Draft(
                    host: host,
                    icon: connection.icon,
                    location: connection.location,
                    smb: SMBService(
                        username: username,
                        useEncryption: connection.useEncryption,
                        legacyPasswordAccount: account
                    ),
                    smbPassword: connectionPassword,
                    smbConnections: [connection]
                ))
            }
        }

        for connection in ssh {
            let host = normalizedHost(connection.host)
            let service = SSHService(
                port: connection.port,
                username: connection.username.trimmingCharacters(in: .whitespacesAndNewlines),
                legacyPasswordAccount: connection.keychainAccount
            )

            if let index = drafts.firstIndex(where: { $0.host == host && $0.ssh == nil }) {
                drafts[index].ssh = service
                drafts[index].sshName = connection.name
                drafts[index].sshID = connection.id
                // The Terminal icon was picked for the computer itself, so it wins.
                drafts[index].icon = connection.icon ?? drafts[index].icon
                drafts[index].location = drafts[index].location ?? connection.location
            } else {
                drafts.append(Draft(
                    host: host,
                    icon: connection.icon,
                    location: connection.location,
                    ssh: service,
                    sshName: connection.name,
                    sshID: connection.id
                ))
            }
        }

        return drafts.map { $0.machine() }
    }

    /// The Keychain account the old Files screens used for a connection.
    static func legacySMBAccount(_ connection: SavedConnection) -> String {
        let host = connection.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let share = connection.share.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = connection.username.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(host)|\(share)|\(username)"
    }

    /// "smb://NAS.local/" → "nas.local", so the same computer entered two ways matches.
    static func normalizedHost(_ host: String) -> String {
        var host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["smb://", "ssh://", "sftp://"] where host.hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        while host.hasSuffix("/") {
            host.removeLast()
        }
        return host
    }

    private static func nonEmpty(_ string: String) -> String? {
        string.isEmpty ? nil : string
    }

    private struct Draft {
        var host: String
        var icon: ConnectionIcon?
        var location: ConnectionLocationSetting?
        var smb: SMBService?
        var smbPassword: String?
        var smbConnections: [SavedConnection] = []
        var ssh: SSHService?
        var sshName: String?
        var sshID: UUID?

        func machine() -> Machine {
            let name = machineName()
            var smb = smb
            smb?.shares = smbConnections.map { connection in
                let shareName = connection.share.trimmingCharacters(in: .whitespacesAndNewlines)
                let oldName = connection.name.trimmingCharacters(in: .whitespacesAndNewlines)
                // Keep the old name only if it says something the machine and
                // share names don't.
                let label = oldName.isEmpty || oldName == name || oldName == shareName ? nil : oldName
                return SMBShare(id: connection.id, name: shareName, label: label)
            }
            // Reuse an old connection's ID, so migrating the same connections
            // again (e.g. restoring an old backup twice) gives the same machine.
            let id = sshID ?? smbConnections.first?.id ?? UUID()
            return Machine(
                id: id,
                name: name,
                icon: icon,
                location: location,
                addresses: host.isEmpty ? [] : [host],
                smb: smb,
                ssh: ssh
            )
        }

        /// The Terminal name if there is one: it named the computer. Otherwise
        /// the Files name when there's a single share, since several shares'
        /// names usually describe the shares.
        private func machineName() -> String {
            if let sshName = trimmed(sshName) {
                return sshName
            }
            let names = smbConnections.compactMap { trimmed($0.name) }
            if Set(names).count == 1, let only = names.first {
                return only
            }
            return host.isEmpty ? "Machine" : host
        }

        private func trimmed(_ string: String?) -> String? {
            guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
                return nil
            }
            return string
        }
    }
}
