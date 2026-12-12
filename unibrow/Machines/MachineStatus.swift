import Combine
import Foundation
import Network
import os

/// Whether each machine's services answer, for the Files, Terminal and
/// Machines lists. It only checks that the port accepts a connection; it
/// doesn't sign in. One store for the app, so every tab shows the same answer.
@MainActor
final class MachineStatusStore: ObservableObject {
    enum Service: Hashable {
        case smb, ssh
    }

    enum Reachability: Equatable {
        case checking
        case online
        case offline
    }

    @Published private(set) var statuses: [Machine.ID: [Service: Reachability]] = [:]

    static let smbPort = 445

    private var refreshTask: Task<Void, Never>?

    func status(of machine: Machine, _ service: Service) -> Reachability? {
        statuses[machine.id]?[service]
    }

    /// Checks every service of every machine, all at once.
    func refresh(_ machines: [Machine]) async {
        refreshTask?.cancel()
        let checks = machines.flatMap { machine -> [(Machine.ID, Service, String, Int)] in
            var checks: [(Machine.ID, Service, String, Int)] = []
            guard !machine.host.isEmpty else { return checks }
            if machine.smb != nil { checks.append((machine.id, .smb, machine.host, Self.smbPort)) }
            if let ssh = machine.ssh { checks.append((machine.id, .ssh, machine.host, ssh.port)) }
            return checks
        }

        var updated: [Machine.ID: [Service: Reachability]] = [:]
        for (id, service, _, _) in checks {
            // Keep showing the last answer while checking again, so rows don't flicker.
            updated[id, default: [:]][service] = statuses[id]?[service] ?? .checking
        }
        statuses = updated

        let task = Task {
            await withTaskGroup(of: (Machine.ID, Service, Bool).self) { group in
                for (id, service, host, port) in checks {
                    group.addTask {
                        (id, service, await PortProbe.isOpen(host: host, port: port))
                    }
                }
                for await (id, service, isOpen) in group {
                    guard !Task.isCancelled else { return }
                    statuses[id, default: [:]][service] = isOpen ? .online : .offline
                }
            }
        }
        refreshTask = task
        await task.value
    }
}

/// Tries a TCP connection to see whether something is listening.
nonisolated enum PortProbe {
    static func isOpen(host: String, port: Int, timeout: TimeInterval = 3) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "unibrow.port-probe")

        return await withCheckedContinuation { continuation in
            let finished = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Bool) -> Void = { result in
                let isFirst = finished.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                guard isFirst else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled, .waiting:
                    // Waiting means refused or no route; it won't fix itself in time.
                    finish(false)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }
}
