import Foundation

/// Hands out a fixed number of slots for thumbnail downloads. Each slot index
/// maps to one of the thumbnail SMB connections, so a slot holder has a
/// connection to itself.
///
/// - Waiters for on-screen tiles are always served before prefetch waiters.
/// - A waiter whose task is cancelled (its tile scrolled away) leaves the queue
///   right away, so the queue only ever holds work someone still wants.
/// - A queued prefetch can be promoted when its tile scrolls into view.
actor ThumbnailLoadLimiter {
    enum Priority {
        case visible
        case prefetch
    }

    private struct Waiter {
        let id: UInt64
        let key: String
        var priority: Priority
        let continuation: CheckedContinuation<Int?, Never>
    }

    private var freeSlots: [Int]
    /// In arrival order; served first in, first out within each priority.
    private var waiters: [Waiter] = []
    private var nextWaiterID: UInt64 = 0

    init(slots: Int) {
        freeSlots = Array((0..<slots).reversed())
    }

    /// Waits for a free slot and returns its index, or nil if the calling task
    /// was cancelled first. A returned slot must be given back with `release`.
    func acquire(key: String, priority: Priority) async -> Int? {
        if Task.isCancelled { return nil }
        if let slot = freeSlots.popLast() { return slot }

        let id = nextWaiterID
        nextWaiterID += 1

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters.append(Waiter(id: id, key: key, priority: priority, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release(_ slot: Int) {
        let next = waiters.firstIndex { $0.priority == .visible } ?? waiters.indices.first
        if let next {
            waiters.remove(at: next).continuation.resume(returning: slot)
        } else {
            freeSlots.append(slot)
        }
    }

    /// Moves a queued prefetch for `key` up with the on-screen requests.
    func promote(_ key: String) {
        for index in waiters.indices where waiters[index].key == key {
            waiters[index].priority = .visible
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: nil)
    }
}
