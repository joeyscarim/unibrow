import SwiftUI

/// The "Unknown Host" / "Host Key Changed!" prompt shared by the session screen and Test Connection.
struct HostKeyTrustAlert: ViewModifier {
    let challenge: SSHHostKeyChallenge?
    let resolve: (_ trusted: Bool) -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                challenge?.isChangedKey == true ? "Host Key Changed!" : "Unknown Host",
                isPresented: isPresented,
                presenting: challenge
            ) { challenge in
                if challenge.isChangedKey {
                    Button("Trust New Key", role: .destructive) {
                        resolve(true)
                    }
                } else {
                    Button("Trust") {
                        resolve(true)
                    }
                }
                Button("Cancel", role: .cancel) {
                    resolve(false)
                }
            } message: { challenge in
                Text(Self.message(for: challenge))
            }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { challenge != nil },
            set: { presented in
                if !presented, challenge != nil {
                    resolve(false)
                }
            }
        )
    }

    private static func message(for challenge: SSHHostKeyChallenge) -> String {
        let address = challenge.port == SavedSSHConnection.defaultPort
            ? challenge.host
            : "\(challenge.host):\(challenge.port)"

        if let previous = challenge.previousFingerprint {
            return """
            The host key for \(address) is different from the one you trusted before. \
            This could mean someone is intercepting the connection, or the server was reinstalled.

            Previous: \(previous)
            New (\(challenge.keyType)): \(challenge.fingerprint)
            """
        }

        return """
        This is the first time connecting to \(address). Verify the fingerprint matches the server before trusting it.

        \(challenge.keyType)
        \(challenge.fingerprint)
        """
    }
}

extension View {
    func hostKeyTrustAlert(
        challenge: SSHHostKeyChallenge?,
        resolve: @escaping (_ trusted: Bool) -> Void
    ) -> some View {
        modifier(HostKeyTrustAlert(challenge: challenge, resolve: resolve))
    }
}
