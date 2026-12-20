import Combine
import Foundation

/// One upload, download or copy in the Transfers list.
///
/// It opens its own connections, copies with `CopyEngine`, and closes them
/// again. Trying again after a failure or a cancel carries on with whatever
/// wasn't copied.
///
/// A copy can instead be one that a machine does by itself (`DirectCopy`),
/// which this only starts and watches. The request still says where it's
/// from and where it's going, for the list and for telling which copies
/// would get in each other's way.
@MainActor
final class TransferJob: ObservableObject, Identifiable {
    enum State: Equatable {
        case waiting
        case running
        case finished
        /// Stopped by a problem, or done with some things left out.
        case failed(String)
        case cancelled

        /// Not waiting and not running: nothing more happens unless it's tried again.
        var isOver: Bool {
            switch self {
            case .waiting, .running: false
            case .finished, .failed, .cancelled: true
            }
        }
    }

    enum Direction {
        case upload
        case download
        case copy
    }

    struct Request {
        var source: PlaceConnector
        /// The file or folder to copy, at the source.
        var sourcePath: String
        var destination: PlaceConnector
        /// Where the copy goes at the destination, name included.
        var destinationPath: String
        /// For a file: replace one already there. For a folder: copy into
        /// one already there.
        var replaceExisting: Bool
    }

    nonisolated let id = UUID()
    let request: Request
    let direction: Direction
    /// The name it will have where it's going.
    let name: String
    /// Where it ends up on this device, for Show in Finder. nil for an upload.
    let localURL: URL?
    /// Set when the machine it's on does the copy itself, rather than the
    /// copy passing through this device.
    let direct: DirectCopy?

    @Published private(set) var state: State = .waiting
    @Published private(set) var progress = TransferProgress.Snapshot()
    @Published private(set) var bytesPerSecond: Double?
    /// Cancel was asked for and the copy is tidying up after itself.
    @Published private(set) var isStopping = false
    /// Whether it's a folder, once the source has been looked at.
    @Published private(set) var isFolder: Bool?

    /// Set by the queue, to start the next job when this one ends.
    var onEnd: (() -> Void)?

    /// One more step after everything has been copied, such as moving a
    /// download from where it was put together to where it was dragged. If it
    /// fails, so does the job.
    var finishing: (() async throws -> Void)?

    private let tracker = TransferProgress()
    private var task: Task<Void, Never>?
    private var endWaiters: [CheckedContinuation<State, Never>] = []

    init(request: Request, direction: Direction, localURL: URL? = nil, direct: DirectCopy.Request? = nil) {
        self.request = request
        self.direction = direction
        self.name = RemotePath.name(of: request.destinationPath)
        self.localURL = localURL
        self.direct = direct.map { DirectCopy($0) }
    }

    /// One machine is doing the copy itself. It carries on without this
    /// device, and nothing of it is kept if it's stopped.
    var isDirect: Bool {
        direct != nil
    }

    /// A machine has this copy under way by itself, so it would carry on
    /// if this app closed now. Not yet true of one still getting ready.
    var carriesOnAlone: Bool {
        state == .running && direct?.isUnderWay == true
    }

    /// 0…1, or nil while the files are still being counted.
    var fractionComplete: Double? {
        if state == .finished { return 1 }
        guard let total = progress.bytesTotal else { return nil }
        if total > 0 { return min(Double(progress.bytesDone) / Double(total), 1) }
        guard let files = progress.filesTotal, files > 0 else { return state == .running ? nil : 0 }
        return min(Double(progress.filesDone) / Double(files), 1)
    }

    /// Seconds left at the current speed, once there's a speed to go by.
    var secondsRemaining: Double? {
        guard state == .running, let total = progress.bytesTotal, let speed = bytesPerSecond, speed > 0 else { return nil }
        return Double(max(0, total - progress.bytesDone)) / speed
    }

    // MARK: - Running

    /// Starts the copy, or starts it again after a failure or a cancel. Only
    /// the queue calls this, so that the limit on running jobs holds.
    func start() {
        guard state == .waiting else { return }
        state = .running
        isStopping = false
        tracker.startOver()
        progress = tracker.snapshot
        bytesPerSecond = nil

        // A cancelled try may still be deleting its unfinished file. Let it
        // finish first, or it could delete the one this try is writing.
        let previous = task
        task = Task { [weak self] in
            await previous?.value
            await self?.run()
        }
    }

    /// Puts a job that failed or was cancelled back in line.
    func prepareToRetry() {
        guard state.isOver, state != .finished else { return }
        state = .waiting
    }

    /// Stops the copy. An unfinished file is deleted; finished ones stay.
    func cancel() {
        switch state {
        case .waiting:
            end(.cancelled)
        case .running:
            isStopping = true
            task?.cancel()
        case .finished, .failed, .cancelled:
            break
        }
    }

    /// Waits until the job is over and returns how it ended.
    func waitUntilOver() async -> State {
        if state.isOver { return state }
        return await withCheckedContinuation { endWaiters.append($0) }
    }

    private func run() async {
        let watcher = Task { [weak self] in
            await self?.watchProgress()
        }
        var source: (any RemoteFileSystem)?
        var destination: (any RemoteFileSystem)?
        var failure: Error?

        do {
            if let direct {
                isFolder = direct.request.isFolder
                try await direct.run(progress: tracker)
            } else {
                let openedSource = try await Self.open(request.source)
                source = openedSource
                let openedDestination = try await Self.open(request.destination)
                destination = openedDestination

                // As it is now, not as a window last listed it.
                guard let entry = try await openedSource.entry(at: request.sourcePath) else {
                    throw CopyError.sourceMissing(RemotePath.name(of: request.sourcePath))
                }
                isFolder = entry.isDirectory

                try await CopyEngine.run(
                    CopyEngine.Request(
                        source: openedSource,
                        sourceEntry: entry,
                        destination: openedDestination,
                        destinationPath: request.destinationPath,
                        replaceExisting: request.replaceExisting
                    ),
                    progress: tracker
                )
            }
        } catch {
            failure = error
        }

        watcher.cancel()
        await source?.close()
        await destination?.close()
        progress = tracker.snapshot

        if failure == nil, progress.problemCount == 0, let finishing {
            do {
                try await finishing()
            } catch {
                failure = error
            }
        }

        if let failure {
            // A copy on a machine that couldn't be reached to be stopped
            // wasn't stopped, whatever was asked for.
            let mayStillBeGoing = (failure as? DirectCopyError)?.mayStillBeGoing == true
            let wasCancelled = (isStopping || failure is CancellationError) && !mayStillBeGoing
            end(wasCancelled ? .cancelled : .failed(FileErrorMessage.describe(failure)))
        } else if progress.problemCount > 0 {
            end(.failed(Self.summary(of: progress)))
        } else {
            // It got to the end, even if cancel was pressed at the last moment.
            end(.finished)
        }
    }

    private func end(_ finalState: State) {
        isStopping = false
        bytesPerSecond = nil
        state = finalState
        let waiters = endWaiters
        endWaiters = []
        for waiter in waiters { waiter.resume(returning: finalState) }
        onEnd?()
    }

    /// Copies the engine's counts to the screen twice a second and works out
    /// the speed from them.
    private func watchProgress() async {
        var last: (date: ContinuousClock.Instant, bytes: Int64)?
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let snapshot = tracker.snapshot
            if snapshot != progress { progress = snapshot }

            let now = ContinuousClock.now
            if let last {
                let seconds = (now - last.date) / .seconds(1)
                // A copy this device only watches hears how far it's got
                // every second or so, or less often. No news for a while
                // isn't a stall: wait for the count to move.
                if isDirect, snapshot.bytesDone == last.bytes, seconds < 20 { continue }
                if seconds > 0 {
                    let sample = Double(max(0, snapshot.bytesDone - last.bytes)) / seconds
                    // Smoothed, so the time left doesn't jump about.
                    bytesPerSecond = bytesPerSecond.map { $0 * 0.6 + sample * 0.4 } ?? sample
                }
            }
            last = (now, snapshot.bytesDone)
        }
    }

    private static func summary(of progress: TransferProgress.Snapshot) -> String {
        let count = progress.problemCount
        let lead = count == 1 ? "1 item couldn't be copied." : "\(count) items couldn't be copied."
        guard let first = progress.problems.first else { return lead }
        return "\(lead)\n\n\(first.name): \(first.message)"
    }

    /// Opens a connection, giving up as soon as this task is cancelled rather
    /// than when the server finally answers (or times out). A connection that
    /// turns up after that is closed.
    private static func open(_ connector: PlaceConnector) async throws -> any RemoteFileSystem {
        try Task.checkCancellation()
        let opening = Task { try await connector.open() }
        let (results, continuation) = AsyncStream<Result<any RemoteFileSystem, Error>>.makeStream()
        Task {
            continuation.yield(await opening.result)
            continuation.finish()
        }
        // Stops waiting when this task is cancelled.
        for await result in results {
            return try result.get()
        }
        Task {
            if let late = try? await opening.value { await late.close() }
        }
        throw CancellationError()
    }
}
