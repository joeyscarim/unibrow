import Foundation

/// Where machine passwords are kept. The app uses the Keychain; tests use
/// `InMemoryPasswordStore`.
protocol PasswordStore: AnyObject {
    /// The password for `account`, or nil if there isn't one.
    func password(for account: String) -> String?
    func setPassword(_ password: String, for account: String)
    func removePassword(for account: String)
}

extension PasswordStore {
    /// Saves `password` and reads it back. Returns false if it didn't stick.
    @discardableResult
    func setPasswordVerified(_ password: String, for account: String) -> Bool {
        setPassword(password, for: account)
        return self.password(for: account) == password
    }
}

final class KeychainPasswordStore: PasswordStore {
    static let shared = KeychainPasswordStore()

    func password(for account: String) -> String? {
        let password = KeychainService.loadPassword(account: account)
        return password.isEmpty ? nil : password
    }

    func setPassword(_ password: String, for account: String) {
        if password.isEmpty {
            KeychainService.deletePassword(account: account)
        } else {
            KeychainService.savePassword(password, account: account)
        }
    }

    func removePassword(for account: String) {
        KeychainService.deletePassword(account: account)
    }
}

final class InMemoryPasswordStore: PasswordStore {
    var passwords: [String: String]

    init(_ passwords: [String: String] = [:]) {
        self.passwords = passwords
    }

    func password(for account: String) -> String? {
        passwords[account]
    }

    func setPassword(_ password: String, for account: String) {
        passwords[account] = password.isEmpty ? nil : password
    }

    func removePassword(for account: String) {
        passwords[account] = nil
    }
}
