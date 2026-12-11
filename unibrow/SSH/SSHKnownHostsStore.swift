import Foundation
import CryptoKit
import NIOCore
import NIOSSH

/// Trust-on-first-use storage for SSH server host keys, keyed by `[host]:port` (OpenSSH style).
/// Host keys are public, so UserDefaults is fine; what matters is noticing when one changes.
nonisolated enum SSHKnownHostsStore {
    private static let storageKey = "ssh_known_hosts"

    static func knownKey(host: String, port: Int) -> String? {
        allKeys()[entryKey(host: host, port: port)]
    }

    static func trust(_ openSSHKey: String, host: String, port: Int) {
        var keys = allKeys()
        keys[entryKey(host: host, port: port)] = openSSHKey
        UserDefaults.standard.set(keys, forKey: storageKey)
    }

    static func removeAll() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    static var count: Int {
        allKeys().count
    }

    /// OpenSSH-style fingerprint, e.g. `SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8`.
    static func fingerprint(ofOpenSSHKey key: String) -> String {
        let parts = key.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else {
            return key
        }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    static func keyType(ofOpenSSHKey key: String) -> String {
        key.split(separator: " ").first.map(String.init) ?? "unknown"
    }

    private static func entryKey(host: String, port: Int) -> String {
        "[\(host.lowercased())]:\(port)"
    }

    private static func allKeys() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]
    }
}

/// What the user is asked to approve when a server presents a key we haven't seen (or a different one).
struct SSHHostKeyChallenge: Identifiable, Equatable, Sendable {
    let id = UUID()
    let host: String
    let port: Int
    let keyType: String
    let fingerprint: String
    /// Non-nil when we previously trusted a *different* key for this host — a possible MITM.
    let previousFingerprint: String?

    var isChangedKey: Bool {
        previousFingerprint != nil
    }
}

struct SSHHostKeyRejectedError: LocalizedError {
    var errorDescription: String? {
        "The server's host key was not trusted."
    }
}

/// Accepts a host key silently if it matches the stored one; otherwise asks `decide` (the UI)
/// and remembers the key if the user trusts it.
nonisolated final class TOFUHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let decide: @Sendable (SSHHostKeyChallenge) async -> Bool

    init(host: String, port: Int, decide: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool) {
        self.host = host
        self.port = port
        self.decide = decide
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presentedKey = String(openSSHPublicKey: hostKey)
        let knownKey = SSHKnownHostsStore.knownKey(host: host, port: port)

        if knownKey == presentedKey {
            validationCompletePromise.succeed(())
            return
        }

        let challenge = SSHHostKeyChallenge(
            host: host,
            port: port,
            keyType: SSHKnownHostsStore.keyType(ofOpenSSHKey: presentedKey),
            fingerprint: SSHKnownHostsStore.fingerprint(ofOpenSSHKey: presentedKey),
            previousFingerprint: knownKey.map(SSHKnownHostsStore.fingerprint(ofOpenSSHKey:))
        )

        // Never block the event loop waiting on the user; complete the promise later.
        let host = host
        let port = port
        let decide = decide
        Task {
            if await decide(challenge) {
                SSHKnownHostsStore.trust(presentedKey, host: host, port: port)
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(SSHHostKeyRejectedError())
            }
        }
    }
}
