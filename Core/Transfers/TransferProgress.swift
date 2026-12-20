import Foundation
import os

/// One thing a transfer couldn't copy, and why.
nonisolated struct TransferProblem: Sendable, Equatable, Identifiable {
    let id = UUID()
    /// Where it is on the side it was being read from.
    let path: String
    let message: String

    var name: String { RemotePath.name(of: path) }
}

/// What a copy has done so far. The copy updates it from wherever it runs;
/// the screen reads `snapshot` a few times a second, so a folder of ten
/// thousand small files doesn't redraw ten thousand times.
///
/// It outlives one try: what was copied is remembered, so trying again after
/// a failure carries on rather than starting over.
nonisolated final class TransferProgress: @unchecked Sendable {
    /// More problems than this are counted but not kept.
    static let keptProblems = 100

    struct Snapshot: Sendable, Equatable {
        var bytesDone: Int64 = 0
        /// nil until the files have been counted.
        var bytesTotal: Int64?
        var filesDone = 0
        /// nil until the files have been counted.
        var filesTotal: Int?
        /// Files found so far, while counting.
        var filesFound = 0
        /// The file being copied now.
        var currentName: String?
        /// The first `keptProblems` things that couldn't be copied.
        var problems: [TransferProblem] = []
        var problemCount = 0
        /// Links to folders, and things that aren't files (sockets, pipes),
        /// which were left out.
        var skipped = 0
    }

    private struct State {
        var snapshot = Snapshot()
        /// Source paths copied, so another try skips them.
        var copied: Set<String> = []
        var isDestinationFolderMade = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var snapshot: Snapshot {
        state.withLock { $0.snapshot }
    }

    /// Whether an earlier try already made the folder being copied into.
    var isDestinationFolderMade: Bool {
        state.withLock { $0.isDestinationFolderMade }
    }

    func hasCopied(_ sourcePath: String) -> Bool {
        state.withLock { $0.copied.contains(sourcePath) }
    }

    /// Clears the counts for another try, keeping what was copied.
    func startOver() {
        state.withLock { $0.snapshot = Snapshot() }
    }

    func found(files: Int) {
        state.withLock { $0.snapshot.filesFound = files }
    }

    func setTotals(files: Int, bytes: Int64) {
        state.withLock {
            $0.snapshot.filesTotal = files
            $0.snapshot.filesFound = files
            $0.snapshot.bytesTotal = bytes
        }
    }

    /// For a copy this device only watches (see `DirectCopy`): how big it
    /// is, once the machine doing it has said.
    func setTotal(bytes: Int64) {
        state.withLock { $0.snapshot.bytesTotal = bytes }
    }

    /// For a copy this device only watches: how much has arrived so far.
    func setBytesDone(_ bytes: Int64) {
        state.withLock { $0.snapshot.bytesDone = max(0, bytes) }
    }

    func madeDestinationFolder() {
        state.withLock { $0.isDestinationFolderMade = true }
    }

    func begin(_ name: String) {
        state.withLock { $0.snapshot.currentName = name }
    }

    /// `bytes` is negative to take back what was counted for a file that then
    /// failed.
    func addBytes(_ bytes: Int64) {
        state.withLock { $0.snapshot.bytesDone = max(0, $0.snapshot.bytesDone + bytes) }
    }

    func finishFile(_ sourcePath: String) {
        state.withLock {
            $0.copied.insert(sourcePath)
            $0.snapshot.filesDone += 1
        }
    }

    /// A file an earlier try copied: counts as done without copying it again.
    func countAlreadyCopied(bytes: Int64) {
        state.withLock {
            $0.snapshot.filesDone += 1
            $0.snapshot.bytesDone += bytes
        }
    }

    func addProblem(_ path: String, _ error: Error) {
        let message = FileErrorMessage.describe(error)
        state.withLock {
            $0.snapshot.problemCount += 1
            if $0.snapshot.problems.count < Self.keptProblems {
                $0.snapshot.problems.append(TransferProblem(path: path, message: message))
            }
        }
    }

    func addSkipped() {
        state.withLock { $0.snapshot.skipped += 1 }
    }
}
