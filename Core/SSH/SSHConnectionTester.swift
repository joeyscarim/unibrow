import Foundation
import Combine
import Citadel
import NIOCore

/// Backs the "Test Connection" button: connects, authenticates, then disconnects —
/// no shell is opened — at each of the machine's addresses. Uses the same
/// host-key trust flow as a real session.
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

    /// Signs in at each address in turn. With several addresses it reports on
    /// each: ones that don't answer (a home address while away) don't count
    /// as failures, as long as one signs in.
    func test(hosts: [String], port: Int, username: String, password: String) {
        cancel()
        result = nil
        isTesting = true

        testTask = Task { [weak self] in
            guard let self else { return }
            let candidates = ReachableAddress.clean(hosts)

            if candidates.count <= 1 {
                do {
                    try await signIn(host: candidates.first ?? "", otherHosts: [], port: port, username: username, password: password)
                    guard !Task.isCancelled else { return }
                    result = .success("Connected and signed in as \(username).")
                } catch {
                    guard !Task.isCancelled else { return }
                    result = .failure(SSHSession.describe(error))
                }
            } else {
                // Check them all at once first, so ones that don't answer
                // don't each wait out the connect timeout.
                let answers = await withTaskGroup(of: (Int, Bool).self) { group in
                    for (index, host) in candidates.enumerated() {
                        group.addTask { (index, await PortProbe.isOpen(host: host, port: port)) }
                    }
                    var answers = [Bool](repeating: false, count: candidates.count)
                    for await (index, isOpen) in group { answers[index] = isOpen }
                    return answers
                }

                var lines: [String] = []
                var signedIn = 0
                var failed = 0
                for (host, answered) in zip(candidates, answers) {
                    guard !Task.isCancelled else { return }
                    guard answered else {
                        lines.append("\(host): no answer.")
                        continue
                    }
                    do {
                        try await signIn(host: host, otherHosts: candidates, port: port, username: username, password: password)
                        lines.append("\(host): signed in as \(username).")
                        signedIn += 1
                    } catch {
                        lines.append("\(host): \(SSHSession.describe(error))")
                        failed += 1
                    }
                }
                guard !Task.isCancelled else { return }
                let message = lines.joined(separator: "\n")
                result = signedIn > 0 && failed == 0 ? .success(message) : .failure(message)
            }

            isTesting = false
            testTask = nil
        }
    }

    private func signIn(host: String, otherHosts: [String], port: Int, username: String, password: String) async throws {
        let validator = TOFUHostKeyValidator(host: host, port: port, otherHosts: otherHosts) { [weak self] challenge in
            await self?.askToTrust(challenge) ?? false
        }
        let client = try await SSHClient.connect(
            host: host,
            port: port,
            authenticationMethod: .passwordBased(username: username, password: password),
            hostKeyValidator: .custom(validator),
            reconnect: .never,
            connectTimeout: .seconds(10)
        )
        try? await client.close()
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
