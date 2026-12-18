import Foundation
import Network
import os

/// Picks which of a machine's addresses to connect to, for machines with more
/// than one (say a home address and a Tailscale address).
///
/// Every address is tried at once, and the first in the user's order that
/// answers wins: an earlier address is waited for until it answers or gives
/// up, so a reachable home address beats a reachable Tailscale one. The
/// answer is remembered until the phone's network changes, so the status
/// check in a list usually means connecting needs no wait at all.
///
/// A machine with one address skips all of this.
nonisolated enum ReachableAddress {
    /// The address to connect to: the first that answers, or the first one if
    /// none do (so the error names the address the user put first).
    static func pick(from addresses: [String], port: Int) async -> String {
        let candidates = clean(addresses)
        guard candidates.count > 1 else { return candidates.first ?? "" }
        return await find(in: candidates, port: port) ?? candidates[0]
    }

    /// The first address that answers, or nil if none do. Also what the status
    /// dots use, which leaves the answer remembered for connecting.
    static func find(in addresses: [String], port: Int) async -> String? {
        let candidates = clean(addresses)
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 {
            return await PortProbe.isOpen(host: candidates[0], port: port) ? candidates[0] : nil
        }

        let key = cacheKey(candidates, port: port)
        let generation = Cache.shared.startMonitoring()
        if let remembered = Cache.shared.answer(for: key) {
            return remembered
        }

        let found = await firstAnswering(candidates, port: port)
        if let found {
            Cache.shared.remember(found, for: key, generation: generation)
        }
        return found
    }

    /// The address last found for these addresses on the current network, if
    /// any, without checking.
    static func remembered(from addresses: [String], port: Int) -> String? {
        let candidates = clean(addresses)
        guard candidates.count > 1 else { return nil }
        return Cache.shared.answer(for: cacheKey(candidates, port: port))
    }

    /// Drops the remembered answer, after connecting to it failed, so the next
    /// try checks every address again.
    static func forget(_ addresses: [String], port: Int) {
        let candidates = clean(addresses)
        guard candidates.count > 1 else { return }
        Cache.shared.forget(cacheKey(candidates, port: port))
    }

    /// Trimmed, without blanks or repeats, in order.
    static func clean(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        return addresses
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    // MARK: Checking

    private static func firstAnswering(_ candidates: [String], port: Int) async -> String? {
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, host) in candidates.enumerated() {
                group.addTask { (index, await PortProbe.isOpen(host: host, port: port)) }
            }
            var answers = [Bool?](repeating: nil, count: candidates.count)
            for await (index, isOpen) in group {
                answers[index] = isOpen
                // The first address that hasn't failed decides: done if it
                // answered, otherwise keep waiting on it.
                guard let first = answers.firstIndex(where: { $0 != false }) else { return nil }
                if answers[first] == true {
                    group.cancelAll()
                    return candidates[first]
                }
            }
            return nil
        }
    }

    private static func cacheKey(_ candidates: [String], port: Int) -> String {
        candidates.map { $0.lowercased() }.joined(separator: "|") + "|\(port)"
    }

    /// Answers per address list and port, cleared whenever the network changes.
    private final class Cache: @unchecked Sendable {
        static let shared = Cache()

        private struct State {
            var answers: [String: String] = [:]
            /// Goes up on every network change, so a check that started on the
            /// old network doesn't store its answer for the new one.
            var generation = 0
            var monitor: NWPathMonitor?
            /// The monitor reports the network it starts on; only later
            /// reports are changes.
            var hasSeenFirstPath = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        /// Starts watching the network the first time, and returns the
        /// current generation.
        func startMonitoring() -> Int {
            let needsMonitor = state.withLock { state -> Bool in
                guard state.monitor == nil else { return false }
                state.monitor = NWPathMonitor()
                return true
            }
            if needsMonitor, let monitor = state.withLock({ $0.monitor }) {
                monitor.pathUpdateHandler = { [weak self] _ in
                    self?.state.withLock { state in
                        guard state.hasSeenFirstPath else {
                            state.hasSeenFirstPath = true
                            return
                        }
                        state.answers.removeAll()
                        state.generation += 1
                    }
                }
                monitor.start(queue: DispatchQueue(label: "unibrow.reachable-address"))
            }
            return state.withLock { $0.generation }
        }

        func answer(for key: String) -> String? {
            state.withLock { $0.answers[key] }
        }

        func remember(_ address: String, for key: String, generation: Int) {
            state.withLock { state in
                guard state.generation == generation else { return }
                state.answers[key] = address
            }
        }

        func forget(_ key: String) {
            state.withLock { state in
                state.answers[key] = nil
            }
        }
    }
}
