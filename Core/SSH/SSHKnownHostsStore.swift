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

    /// Forgets one host's key, so the next connection asks again as if it were new.
    static func forget(host: String, port: Int) {
        var keys = allKeys()
        keys[entryKey(host: host, port: port)] = nil
        UserDefaults.standard.set(keys, forKey: storageKey)
    }

    static func removeAll() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    static var count: Int {
        allKeys().count
    }

    /// Every trusted key, sorted by address then port.
    static func all() -> [SSHKnownHost] {
        allKeys()
            .compactMap { entry, key in
                guard let (host, port) = parseEntryKey(entry) else { return nil }
                return SSHKnownHost(host: host, port: port, openSSHKey: key)
            }
            .sorted {
                $0.host.localizedStandardCompare($1.host) == .orderedAscending
                    || ($0.host == $1.host && $0.port < $1.port)
            }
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

    /// Reads `[host]:port` back. The host can hold colons (IPv6), so split at
    /// the last `]:`.
    private static func parseEntryKey(_ entry: String) -> (String, Int)? {
        guard entry.hasPrefix("["),
              let close = entry.range(of: "]:", options: .backwards),
              let port = Int(entry[close.upperBound...]) else {
            return nil
        }
        let host = String(entry[entry.index(after: entry.startIndex)..<close.lowerBound])
        return host.isEmpty ? nil : (host, port)
    }

    private static func allKeys() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]
    }
}

/// One trusted host key, for Settings → Terminal → Known Hosts.
nonisolated struct SSHKnownHost: Identifiable, Hashable, Sendable {
    let host: String
    let port: Int
    let openSSHKey: String

    var id: String { "[\(host)]:\(port)" }

    /// e.g. `nas.local`, or `nas.local:2222` off the usual port.
    @MainActor var address: String {
        port == SavedSSHConnection.defaultPort ? host : "\(host):\(port)"
    }

    var keyType: String {
        SSHKnownHostsStore.keyType(ofOpenSSHKey: openSSHKey)
    }

    var fingerprint: String {
        SSHKnownHostsStore.fingerprint(ofOpenSSHKey: openSSHKey)
    }

    /// Short name for the key type, e.g. "ED25519".
    var keyTypeName: String {
        switch keyType {
        case "ssh-ed25519": "ED25519"
        case "ssh-rsa", "rsa-sha2-256", "rsa-sha2-512": "RSA"
        case let type where type.hasPrefix("ecdsa-sha2-"): "ECDSA"
        default: keyType
        }
    }

    /// The command that prints this fingerprint on the machine itself, to
    /// compare against.
    var checkCommand: String {
        let file = switch keyTypeName {
        case "ED25519": "ssh_host_ed25519_key.pub"
        case "RSA": "ssh_host_rsa_key.pub"
        case "ECDSA": "ssh_host_ecdsa_key.pub"
        default: "ssh_host_*_key.pub"
        }
        return "ssh-keygen -lf /etc/ssh/\(file)"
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
///
/// `otherHosts` are the machine's other addresses. An address seen for the
/// first time that presents a key already trusted at one of them is the same
/// machine, so its key is trusted without asking. A key that *changed* at an
/// address is always asked about.
nonisolated final class TOFUHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let otherHosts: [String]
    private let decide: @Sendable (SSHHostKeyChallenge) async -> Bool

    init(
        host: String,
        port: Int,
        otherHosts: [String] = [],
        decide: @escaping @Sendable (SSHHostKeyChallenge) async -> Bool
    ) {
        self.host = host
        self.port = port
        self.otherHosts = otherHosts.filter { $0.lowercased() != host.lowercased() }
        self.decide = decide
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presentedKey = String(openSSHPublicKey: hostKey)
        let knownKey = SSHKnownHostsStore.knownKey(host: host, port: port)

        if knownKey == presentedKey {
            validationCompletePromise.succeed(())
            return
        }

        if knownKey == nil, otherHosts.contains(where: { SSHKnownHostsStore.knownKey(host: $0, port: self.port) == presentedKey }) {
            SSHKnownHostsStore.trust(presentedKey, host: host, port: port)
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
