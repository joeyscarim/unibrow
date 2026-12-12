import Combine
import Foundation
import SwiftUI

/// The saved machines, and their passwords.
///
/// Machines are saved in UserDefaults; passwords are in the Keychain under
/// `machine|<id>|smb` and `machine|<id>|ssh`. Machines that came from the old
/// connections also remember where their password used to be, and fall back to
/// it (copying it over) if their own item is missing.
@MainActor
final class MachinesStore: ObservableObject {
    static let storageKey = "machines"
    static let migrationKey = "machines_migration_v1_done"

    @Published private(set) var machines: [Machine] = []

    private let defaults: UserDefaults
    private let passwords: PasswordStore

    /// `passwords` defaults to the Keychain.
    init(defaults: UserDefaults = .standard, passwords: PasswordStore? = nil) {
        self.defaults = defaults
        self.passwords = passwords ?? KeychainPasswordStore.shared
        machines = Self.load(from: defaults)
    }

    func machine(withID id: Machine.ID) -> Machine? {
        machines.first { $0.id == id }
    }

    // MARK: Editing

    func add(_ machine: Machine) {
        machines.append(machine)
        save()
    }

    func update(_ machine: Machine) {
        guard let index = machines.firstIndex(where: { $0.id == machine.id }) else { return }
        let old = machines[index]
        machines[index] = machine
        save()
        // Turning a service off forgets its password.
        if old.smb != nil, machine.smb == nil { removePasswords(for: machine.id, kind: .smb, legacy: old.smb?.legacyPasswordAccount) }
        if old.ssh != nil, machine.ssh == nil { removePasswords(for: machine.id, kind: .ssh, legacy: old.ssh?.legacyPasswordAccount) }
    }

    func delete(_ machine: Machine) {
        guard let index = machines.firstIndex(where: { $0.id == machine.id }) else { return }
        let removed = machines.remove(at: index)
        save()
        removePasswords(for: removed.id, kind: .smb, legacy: removed.smb?.legacyPasswordAccount)
        removePasswords(for: removed.id, kind: .ssh, legacy: removed.ssh?.legacyPasswordAccount)
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        machines.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: Passwords

    enum PasswordKind: String {
        case smb, ssh
    }

    static func passwordAccount(for machineID: Machine.ID, kind: PasswordKind) -> String {
        "machine|\(machineID.uuidString)|\(kind.rawValue)"
    }

    /// The password for the machine with this ID, or "" if there's none.
    func password(forMachineID id: Machine.ID, kind: PasswordKind) -> String {
        machine(withID: id).map { password(for: $0, kind: kind) } ?? ""
    }

    /// The machine's password for `kind`, or "" if none is saved.
    func password(for machine: Machine, kind: PasswordKind) -> String {
        let account = Self.passwordAccount(for: machine.id, kind: kind)
        if let password = passwords.password(for: account) {
            return password
        }
        guard let legacy = legacyAccount(of: machine, kind: kind),
              let password = passwords.password(for: legacy) else {
            return ""
        }
        // Found under the old account: copy it to the machine's own. The old
        // item stays until the machine is deleted.
        passwords.setPasswordVerified(password, for: account)
        return password
    }

    /// Saves the machine's password for `kind`. An empty password removes it.
    func setPassword(_ password: String, for machine: Machine, kind: PasswordKind) {
        let account = Self.passwordAccount(for: machine.id, kind: kind)
        if password.isEmpty {
            passwords.removePassword(for: account)
        } else {
            passwords.setPassword(password, for: account)
        }
        // The machine's own item is now the only source of truth.
        if let legacy = legacyAccount(of: machine, kind: kind) {
            removeLegacyPassword(legacy, keeping: machine.id)
            clearLegacyAccount(of: machine.id, kind: kind)
        }
    }

    private func legacyAccount(of machine: Machine, kind: PasswordKind) -> String? {
        switch kind {
        case .smb: machine.smb?.legacyPasswordAccount
        case .ssh: machine.ssh?.legacyPasswordAccount
        }
    }

    private func clearLegacyAccount(of machineID: Machine.ID, kind: PasswordKind) {
        guard let index = machines.firstIndex(where: { $0.id == machineID }) else { return }
        switch kind {
        case .smb: machines[index].smb?.legacyPasswordAccount = nil
        case .ssh: machines[index].ssh?.legacyPasswordAccount = nil
        }
        save()
    }

    private func removePasswords(for machineID: Machine.ID, kind: PasswordKind, legacy: String?) {
        passwords.removePassword(for: Self.passwordAccount(for: machineID, kind: kind))
        if let legacy {
            removeLegacyPassword(legacy, keeping: machineID)
        }
    }

    /// Removes an old-style Keychain item unless another machine still falls back to it.
    private func removeLegacyPassword(_ account: String, keeping machineID: Machine.ID) {
        let stillUsed = machines.contains { other in
            other.id != machineID
                && (other.smb?.legacyPasswordAccount == account || other.ssh?.legacyPasswordAccount == account)
        }
        if !stillUsed {
            passwords.removePassword(for: account)
        }
    }

    // MARK: Migration

    /// Builds machines from the old Files and Terminal connections, once.
    /// Passwords are copied to the machines' own Keychain items and checked;
    /// the old items are left in place as a fallback. Returns whether it ran.
    @discardableResult
    func migrateIfNeeded(smb: [SavedConnection], ssh: [SavedSSHConnection]) -> Bool {
        guard !defaults.bool(forKey: Self.migrationKey) else { return false }

        let migrated = MachineMigration.machines(smb: smb, ssh: ssh) { [passwords] account in
            passwords.password(for: account)
        }

        for machine in migrated {
            for kind in [PasswordKind.smb, .ssh] {
                guard let legacy = legacyAccount(of: machine, kind: kind) else { continue }
                // SMB connections saved by very old builds kept the password inline.
                let inline = kind == .smb
                    ? smb.first { MachineMigration.legacySMBAccount($0) == legacy }?.password
                    : nil
                guard let password = passwords.password(for: legacy) ?? inline.flatMap({ $0.isEmpty ? nil : $0 }) else {
                    continue
                }
                // If this doesn't stick, the fallback to the old item still works.
                passwords.setPasswordVerified(password, for: Self.passwordAccount(for: machine.id, kind: kind))
            }
        }

        // Machines added since (there shouldn't be any) are kept.
        machines = migrated + machines
        guard save() else { return false }
        defaults.set(true, forKey: Self.migrationKey)
        return true
    }

    /// Where the old Files and Terminal screens saved their connections. Left
    /// in place after migrating, so going back to an older build still works.
    static let legacySMBKey = "saved_connections"
    static let legacySSHKey = "saved_ssh_connections"

    /// Runs the migration on the connections the old screens saved. If either
    /// list is there but can't be read, nothing happens, so a bad read can't
    /// mark the migration done with connections missing.
    func migrateLegacyConnectionsIfNeeded() {
        guard !defaults.bool(forKey: Self.migrationKey) else { return }
        guard let smb = Self.decodeLegacy([SavedConnection].self, key: Self.legacySMBKey, from: defaults),
              let ssh = Self.decodeLegacy([SavedSSHConnection].self, key: Self.legacySSHKey, from: defaults) else {
            return
        }
        migrateIfNeeded(smb: smb, ssh: ssh)
    }

    private static func decodeLegacy<T: Decodable & RangeReplaceableCollection>(
        _ type: T.Type, key: String, from defaults: UserDefaults
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return T() }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Backups

    /// Adds machines from a backup, skipping any already here (same ID).
    /// Backups have no passwords; a machine deleted and restored on the same
    /// device needs its password again. Returns how many were added.
    @discardableResult
    func restore(_ restored: [Machine]) -> Int {
        let existing = Set(machines.map(\.id))
        let new = restored.filter { !existing.contains($0.id) }
        guard !new.isEmpty else { return 0 }
        machines.append(contentsOf: new)
        save()
        return new.count
    }

    /// Restores a backup made before machines existed, by merging its
    /// connections the same way the migration does. The old Keychain items on
    /// this device, if any, are used as a fallback for passwords.
    @discardableResult
    func restoreLegacy(smb: [SavedConnection], ssh: [SavedSSHConnection]) -> Int {
        let migrated = MachineMigration.machines(smb: smb, ssh: ssh) { [passwords] account in
            passwords.password(for: account)
        }
        return restore(migrated)
    }

    /// The machines as they go into a backup: without pointers to this
    /// device's old Keychain items, which mean nothing elsewhere.
    var machinesForBackup: [Machine] {
        machines.map { machine in
            var machine = machine
            machine.smb?.legacyPasswordAccount = nil
            machine.ssh?.legacyPasswordAccount = nil
            return machine
        }
    }

    // MARK: Storage

    /// Writes the machines and reads them back. Returns false if that failed.
    @discardableResult
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(machines) else { return false }
        defaults.set(data, forKey: Self.storageKey)
        return defaults.data(forKey: Self.storageKey) == data
    }

    private static func load(from defaults: UserDefaults) -> [Machine] {
        guard let data = defaults.data(forKey: storageKey),
              let machines = try? JSONDecoder().decode([Machine].self, from: data) else {
            return []
        }
        return machines
    }
}
