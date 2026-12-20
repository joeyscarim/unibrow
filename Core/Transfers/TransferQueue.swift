import Combine
import Foundation

/// Every upload and download, running a few at a time and in the order they
/// were added.
@MainActor
final class TransferQueue: ObservableObject {
    @Published private(set) var jobs: [TransferJob] = []

    /// Sends each job as it ends, so a window showing where it went can reload.
    let ended = PassthroughSubject<TransferJob, Never>()

    /// How many jobs run at once. Each has its own connections.
    let limit: Int

    private var observations: [UUID: AnyCancellable] = [:]
    #if os(macOS)
    /// Keeps the Mac awake while something is running.
    private var activity: NSObjectProtocol?
    #endif

    init(limit: Int = 2) {
        self.limit = max(1, limit)
    }

    var runningCount: Int {
        jobs.count { $0.state == .running }
    }

    /// Jobs running or waiting their turn.
    var activeCount: Int {
        jobs.count { !$0.state.isOver }
    }

    /// The combined progress of everything running, 0…1, or nil when nothing
    /// is or the sizes aren't known yet.
    var overallFraction: Double? {
        let running = jobs.filter { $0.state == .running }
        guard !running.isEmpty else { return nil }
        var done: Int64 = 0
        var total: Int64 = 0
        for job in running {
            guard let jobTotal = job.progress.bytesTotal else { return nil }
            done += job.progress.bytesDone
            total += jobTotal
        }
        return total > 0 ? min(Double(done) / Double(total), 1) : nil
    }

    // MARK: - Changing the list

    func add(_ job: TransferJob) {
        jobs.append(job)
        job.onEnd = { [weak self, weak job] in
            guard let self, let job else { return }
            self.ended.send(job)
            self.startWaitingJobs()
        }
        // Redraw the list's summary (badge, overall progress) as jobs change.
        observations[job.id] = job.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        startWaitingJobs()
    }

    func cancel(_ job: TransferJob) {
        job.cancel()
    }

    func cancelAll() {
        for job in jobs { job.cancel() }
    }

    /// Tries a job that failed or was cancelled again.
    func retry(_ job: TransferJob) {
        job.prepareToRetry()
        startWaitingJobs()
    }

    /// Takes a job that's over off the list.
    func remove(_ job: TransferJob) {
        guard job.state.isOver else { return }
        jobs.removeAll { $0.id == job.id }
        observations[job.id] = nil
    }

    /// Takes every job that's over off the list.
    func clearFinished() {
        for job in jobs where job.state.isOver {
            observations[job.id] = nil
        }
        jobs.removeAll { $0.state.isOver }
    }

    /// Waits until nothing is running or waiting.
    func waitUntilIdle() async {
        while let job = jobs.first(where: { !$0.state.isOver }) {
            _ = await job.waitUntilOver()
        }
    }

    // MARK: - Scheduling

    private func startWaitingJobs() {
        for job in jobs where job.state == .waiting {
            let running = jobs.filter { $0.state == .running }
            guard running.count < limit else { break }
            // Two copies to the same place would write the same unfinished
            // file, so the second waits for the first.
            if running.contains(where: { Self.overlap($0, job) }) { continue }
            job.start()
        }
        updateActivity()
    }

    /// Whether two jobs write to the same file, or one writes inside the
    /// folder the other is writing.
    static func overlap(_ first: TransferJob, _ second: TransferJob) -> Bool {
        guard first.request.destination.key == second.request.destination.key else { return false }
        // Capitals ignored: most servers, and this Mac's own disk, take
        // "A.txt" and "a.txt" for one file. Where they don't, two copies wait
        // their turn for nothing.
        let one = first.request.destinationPath.lowercased()
        let other = second.request.destinationPath.lowercased()
        return RemotePath.isInside(one, folder: other) || RemotePath.isInside(other, folder: one)
    }

    private func updateActivity() {
        #if os(macOS)
        // A copy that a machine does by itself goes on whether this Mac
        // sleeps or not.
        let isBusy = jobs.contains { $0.state == .running && !$0.isDirect }
        if isBusy, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Transferring files"
            )
        } else if !isBusy, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
        #endif
    }
}
