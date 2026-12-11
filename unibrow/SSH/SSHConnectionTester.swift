import Foundation
import Combine
import Citadel
import NIOCore

/// Backs the "Test Connection" button: connects, authenticates, then disconnects —
/// no shell is opened. Uses the same host-key trust flow as a real session.
@MainActor
final class SSHConnectionTester: ObservableObject {
    enum Result: Equatable {
        case success(String)
        case failure(String)
    }

    @Published private(set) var isTesting = false
    @Published private(set) var result: Result?
    @Published private(set) var pendingHostKey: SSHHostKeyChallenge?

    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    private var testTask: Task<Void, Never>?

    func test(host: String, port: Int, username: String, password: String) {
        cancel()
        result = nil
        isTesting = true

        testTask = Task { [weak self] in
            guard let self else { return }

            let validator = TOFUHostKeyValidator(host: host, port: port) { [weak self] challenge in
                await self?.askToTrust(challenge) ?? false
            }

            do {
                let client = try await SSHClient.connect(
                    host: host,
                    port: port,
                    authenticationMethod: .passwordBased(username: username, password: password),
                    hostKeyValidator: .custom(validator),
                    reconnect: .never,
                    connectTimeout: .seconds(10)
                )
                try? await client.close()

                guard !Task.isCancelled else { return }
                result = .success("Connected and signed in as \(username).")
            } catch {
                guard !Task.isCancelled else { return }
                result = .failure(SSHSession.describe(error))
            }

            isTesting = false
            testTask = nil
        }
    }

    func cancel() {
        resolveHostKey(trusted: false)
        testTask?.cancel()
        testTask = nil
        isTesting = false
    }

    func clearResult() {
        result = nil
    }

    func resolveHostKey(trusted: Bool) {
        pendingHostKey = nil
        hostKeyContinuation?.resume(returning: trusted)
        hostKeyContinuation = nil
    }

    private func askToTrust(_ challenge: SSHHostKeyChallenge) async -> Bool {
        resolveHostKey(trusted: false)
        return await withCheckedContinuation { continuation in
            hostKeyContinuation = continuation
            pendingHostKey = challenge
        }
    }
}
