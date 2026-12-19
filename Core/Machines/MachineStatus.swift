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
    /// For machines with several addresses: the one that answered, shown in
    /// the lists. Missing until a check finds one.
    @Published private(set) var reachableAddresses: [Machine.ID: String] = [:]

    static let smbPort = 445

    private var refreshTask: Task<Void, Never>?

    func status(of machine: Machine, _ service: Service) -> Reachability? {
        statuses[machine.id]?[service]
    }

    /// The address the machine is reached at: the one that answered last
    /// check, or its first.
    func address(of machine: Machine) -> String {
        guard machine.addresses.count > 1 else { return machine.host }
        return reachableAddresses[machine.id] ?? machine.host
    }

    /// Checks every service of every machine, all at once. A service with
    /// several addresses is online if any of them answers.
    func refresh(_ machines: [Machine]) async {
        refreshTask?.cancel()
        let checks = machines.flatMap { machine -> [(Machine.ID, Service, [String], Int)] in
            var checks: [(Machine.ID, Service, [String], Int)] = []
            let addresses = ReachableAddress.clean(machine.addresses)
            guard !addresses.isEmpty else { return checks }
            if let ssh = machine.ssh { checks.append((machine.id, .ssh, addresses, ssh.port)) }
            if machine.smb != nil { checks.append((machine.id, .smb, addresses, Self.smbPort)) }
            return checks
        }

        var updated: [Machine.ID: [Service: Reachability]] = [:]
        for (id, service, _, _) in checks {
            // Keep showing the last answer while checking again, so rows don't flicker.
            updated[id, default: [:]][service] = statuses[id]?[service] ?? .checking
        }
        statuses = updated
        let ids = Set(checks.map(\.0))
        reachableAddresses = reachableAddresses.filter { ids.contains($0.key) }

        let task = Task {
            await withTaskGroup(of: (Machine.ID, Service, [String], String?).self) { group in
                for (id, service, addresses, port) in checks {
                    group.addTask {
                        (id, service, addresses, await ReachableAddress.find(in: addresses, port: port))
                    }
                }
                for await (id, service, addresses, found) in group {
                    guard !Task.isCancelled else { return }
                    statuses[id, default: [:]][service] = found == nil ? .offline : .online
                    // SSH's answer wins when both services have one.
                    guard addresses.count > 1, let found,
                          service == .ssh || statuses[id]?[.ssh] != .online else { continue }
                    reachableAddresses[id] = found
                }
                // Nothing answered: go back to showing the first address.
                for id in ids where statuses[id]?.values.allSatisfy({ $0 == .offline }) == true {
                    reachableAddresses[id] = nil
                }
            }
        }
        refreshTask = task
        await task.value
    }
}

/// Tries a TCP connection to see whether something is listening.
nonisolated enum PortProbe {
    /// Gives up early, answering false, if the task is cancelled.
    static func isOpen(host: String, port: Int, timeout: TimeInterval = 3) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "unibrow.port-probe")

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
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
                guard !Task.isCancelled else {
                    finish(false)
                    return
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
            }
        } onCancel: {
            // Reported as .cancelled, which finishes the check.
            connection.cancel()
        }
    }
}
