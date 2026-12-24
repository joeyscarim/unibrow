import Foundation

/// One machine copying a file or folder straight to another over SSH, or to
/// another folder of its own, instead of the copy passing through this
/// device. It's quicker when the two machines are close to each other, and
/// it carries on if this app closes.
///
/// The work is done by the scripts in `DirectTransferScripts`, run on the
/// machines through `ShellConnector`s. This starts the copy, watches it from
/// both ends (the sender knows whether it's still going, the receiver how
/// much has arrived), and stops it when asked.
///
/// It differs from a copy through this device in two ways worth knowing.
/// Replacing a folder deletes the one that's there rather than adding to it,
/// and a copy that's stopped leaves nothing behind, so trying again starts
/// from the beginning.
@MainActor
final class DirectCopy {
    nonisolated struct Request: Sendable {
        /// The machine that sends.
        var source: ShellConnector
        /// The file or folder, as a path on the source machine's own disk.
        var sourcePath: String
        /// The machine it goes to. nil when that's the source itself.
        var destination: ShellConnector?
        /// How the source signs in to the destination. nil with `destination`.
        var route: DirectTransferScripts.Destination?
        /// The folder it goes into, as a path on the destination's own disk.
        var destinationFolder: String
        /// What it's called there.
        var name: String
        var isFolder: Bool
        /// Take the place of what's there with that name. A folder there is
        /// deleted, once the new one has all arrived.
        var replace: Bool
        /// When the file was last changed, so the copy can be dated the same.
        var modified: Date?

        /// The name of the machine it ends up on.
        var destinationName: String {
            destination?.name ?? source.name
        }
    }

    /// What the source machine said when asked whether it can do a copy.
    nonisolated struct Check: Sendable, Equatable {
        enum Login: Sendable, Equatable {
            case ok
            /// There's no `ssh` command on the source.
            case noSSH
            /// The destination turned it down, or didn't answer. The lines
            /// say why, as `ssh` put it.
            case failed([String])
        }

        var isMac = false
        var sourceIsThere = false
        var login = Login.failed([])
        /// The destination's address that the source signed in at, when it
        /// has several.
        var host: String?
        /// The file's size, or the total size of the folder's files.
        var bytes: Int64?
        /// The folder's own path, when the path asked about is a link to it.
        var realPath: String?
        var canPackFolders = true
        /// The folder would be copied into itself.
        var isInsideItself = false

        /// Signing in failed because the destination wants a key (or a
        /// password) the source doesn't have: what setting up a key fixes.
        var needsKey: Bool {
            guard case .failed(let details) = login else { return false }
            return details.contains { $0.localizedCaseInsensitiveContains("permission denied") }
        }
    }

    /// Polls that can fail in a row before the copy is given up on as out of
    /// reach. Each waits longer than the last, a minute or so in all: long
    /// enough for a Mac to wake and find its network.
    nonisolated static let usualPatience = 9

    let request: Request
    private let patience: Int
    /// How long the machines get to answer each thing they're asked while
    /// the copy is watched.
    private let wait: Duration
    /// The least time between tries at reaching a receiving machine that
    /// stopped answering.
    private let receiverRetryGap: Duration

    /// The copy started on the source machine and not yet known to be over.
    /// It outlives a try that lost touch with the machine, so trying again
    /// picks the same copy up rather than starting a second one beside it.
    private var running: (id: String, total: Int64)?

    init(
        _ request: Request,
        patience: Int = DirectCopy.usualPatience,
        wait: Duration = MachineShell.usualWait,
        receiverRetryGap: Duration = .seconds(5)
    ) {
        self.request = request
        self.patience = patience
        self.wait = wait
        self.receiverRetryGap = receiverRetryGap
    }

    /// The source machine has been asked to start the copy, and it isn't
    /// known to be over. From then on it carries on whether or not anyone
    /// is watching. Until then there's only the getting ready, which stops
    /// with whoever's doing it.
    var isUnderWay: Bool {
        running != nil
    }

    // MARK: - Running

    /// Does the copy and returns once it's all there. Throws
    /// `CancellationError` if the task was cancelled, after stopping the
    /// copy and deleting what had arrived.
    ///
    /// A copy that couldn't be reached to be stopped isn't said to have
    /// been: that throws a `DirectCopyError` that `mayStillBeGoing`.
    func run(progress: TransferProgress) async throws {
        guard DirectTransferScripts.isSafeName(request.name) else {
            throw DirectCopyError("“\(request.name)” can't be used as a name there.")
        }
        let shells = Shells(request, receiverRetryGap: receiverRetryGap)
        defer { shells.close() }
        do {
            try await shells.open()
            try await copy(shells, progress)
        } catch is CancellationError {
            // Stopped before it got to a copy that an earlier try left
            // going. That one is stopped too, if it can be reached.
            guard let left = running else { throw CancellationError() }
            try await settle(stop(left, shells), left, progress)
        }
    }

    private func copy(_ shells: Shells, _ progress: TransferProgress) async throws {
        if let earlier = running {
            // A try that lost touch: the copy may have carried on, or even
            // finished, without anyone watching.
            switch try await poll(earlier.id, on: shells.sender) {
            case .running:
                progress.setTotal(bytes: earlier.total)
                try await watch(earlier, shells, progress)
                return
            case .finished:
                progress.setTotal(bytes: earlier.total)
                progress.setBytesDone(earlier.total)
                await forget(earlier, shells)
                return
            case .failed:
                await forget(earlier, shells)
            }
        }

        let check = try await Self.check(request, on: shells.sender)
        try Task.checkCancellation()
        if let problem = Self.problem(in: check, for: request) {
            throw DirectCopyError(problem)
        }
        guard let total = check.bytes else {
            throw DirectCopyError("Couldn't work out how big it is on \(request.source.name).")
        }
        progress.setTotal(bytes: total)

        var route = request.route
        if let host = check.host, route?.candidateHosts.contains(host) == true {
            route?.host = host
        }
        let job = (id: UUID().uuidString, total: total)
        let script = DirectTransferScripts.start(
            jobID: job.id,
            sourcePath: check.realPath ?? request.sourcePath,
            destination: route,
            destinationFolder: request.destinationFolder,
            name: request.name,
            expectedSize: total,
            isFolder: request.isFolder,
            replace: request.replace,
            modified: request.modified
        )
        // Remembered before it's asked for: if only the answer is lost, the
        // copy is going all the same, and the next try has to find it.
        running = job
        // To its end even if the task is cancelled meanwhile: whether the
        // copy started has to be known for it to be stopped.
        let sender = shells.sender
        let started = await Self.regardless { [wait] in try? await sender.run(script, within: wait) }
        guard let started, started.contains("started") else {
            if await stop(job, shells) == .outOfReach { throw outOfReach }
            try Task.checkCancellation()
            throw DirectCopyError("Couldn't start the copy on \(request.source.name).")
        }
        try await watch(job, shells, progress)
    }

    /// The copy couldn't be told to stop, so it may not have.
    private var outOfReach: DirectCopyError {
        DirectCopyError(
            "Couldn't reach \(request.source.name) to stop the copy, so it may still be going there. Try again to pick it back up.",
            mayStillBeGoing: true
        )
    }

    /// Follows a running copy to its end. If the task is cancelled, stops
    /// the copy first.
    private func watch(_ job: (id: String, total: Int64), _ shells: Shells, _ progress: TransferProgress) async throws {
        do {
            try await follow(job, shells, progress)
        } catch is CancellationError {
            try settle(await stop(job, shells), job, progress)
        }
    }

    /// Ends a try that was told to stop, by how stopping the copy went.
    private func settle(_ stopped: Stopped, _ job: (id: String, total: Int64), _ progress: TransferProgress) throws {
        switch stopped {
        case .hadFinished:
            // It got to the end just as it was being stopped.
            progress.setTotal(bytes: job.total)
            progress.setBytesDone(job.total)
        case .stopped:
            throw CancellationError()
        case .outOfReach:
            throw outOfReach
        }
    }

    private func follow(_ job: (id: String, total: Int64), _ shells: Shells, _ progress: TransferProgress) async throws {
        let partial = DirectTransferScripts.partialPath(folder: request.destinationFolder, name: request.name)
        // Quick looks at first, so something small is done in a moment.
        var wait = Duration.milliseconds(150)
        var failures = 0

        while true {
            try await Task.sleep(for: wait)
            wait = min(wait * 2, .seconds(1))

            let outcome: Outcome
            do {
                outcome = try await poll(job.id, on: shells.sender)
                failures = 0
            } catch {
                try Task.checkCancellation()
                failures += 1
                guard failures <= patience else {
                    throw DirectCopyError(
                        "Lost touch with \(request.source.name), which is doing the copy. It may still be going: try again to pick it back up.",
                        mayStillBeGoing: true
                    )
                }
                // On a new connection: the old one may have gone with the network.
                await shells.reconnect()
                wait = .seconds(min(failures * 2, 10))
                continue
            }

            switch outcome {
            case .running:
                let asked = ContinuousClock.now
                if let arrived = await arrived(at: partial, shells) {
                    progress.setBytesDone(min(arrived, job.total))
                }
                // Adding up a folder of many files takes the machine a
                // while. Don't keep it at that instead of at the copy.
                let took = ContinuousClock.now - asked
                if took * 4 > wait { wait = min(took * 4, .seconds(15)) }
            case .finished:
                progress.setBytesDone(job.total)
                await forget(job, shells)
                return
            case .failed(let message):
                await forget(job, shells)
                throw DirectCopyError(await explain(message, shells))
            }
        }
    }

    // MARK: - Asking the machines

    private enum Outcome {
        case running
        case finished
        case failed(String)
    }

    private func poll(_ jobID: String, on shell: MachineShell) async throws -> Outcome {
        let result = DirectTransferScripts.fields(
            try await shell.run(DirectTransferScripts.poll(jobID: jobID), within: wait)
        )
        if result["running"] != nil { return .running }
        let code = result["exit"]?.first
        if code == "0" { return .finished }
        // A machine that answers with nothing at all isn't saying the copy
        // stopped: that's a poll that failed.
        guard code != nil || result["gone"] != nil else {
            throw DirectCopyError("\(request.source.name) didn't answer.")
        }
        if let said = result["log"]?.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return .failed(said)
        }
        if let code, !code.isEmpty { return .failed("The copy stopped with error \(code).") }
        return .failed("The copy stopped before it finished.")
    }

    /// How many bytes have arrived, or nil if the destination didn't say.
    private func arrived(at partial: String, _ shells: Shells) async -> Int64? {
        do {
            // Longer than most: adding up a folder of many files takes a while.
            let output = try await shells.receiver.run(DirectTransferScripts.partialSize(partialPath: partial), within: wait * 4)
            return DirectTransferScripts.fields(output)["bytes"]?.first.flatMap { Int64($0) }
        } catch {
            // Only the progress bar goes without. A lost connection is
            // made again for the next look.
            if !Task.isCancelled { await shells.reconnectReceiver() }
            return nil
        }
    }

    /// Adds what a Mac needs changing when that's why the copy failed.
    private func explain(_ message: String, _ shells: Shells) async -> String {
        guard message.contains("Operation not permitted") else { return message }
        // Either end can be the Mac that kept SSH out of a folder.
        for shell in [shells.sender, shells.receiver] {
            let system = try? await shell.run("uname -s\nexit 0\n", within: wait)
            if system?.contains("Darwin") == true { return message + "\n\n" + Self.macDiskAccessHint }
        }
        return message
    }

    private enum Stopped {
        case stopped
        /// It had got to the end already, so nothing was deleted.
        case hadFinished
        /// The machine doing it couldn't be told to stop.
        case outOfReach
    }

    /// Stops a copy and deletes what had arrived.
    private func stop(_ job: (id: String, total: Int64), _ shells: Shells) async -> Stopped {
        let partial = DirectTransferScripts.partialPath(folder: request.destinationFolder, name: request.name)
        let cancel = DirectTransferScripts.cancel(jobID: job.id)
        // In a task of its own: the one asking has been cancelled, and what
        // tidies up after it still has to get through.
        let outcome: Stopped = await Self.regardless { [self] in
            if (try? await shells.sender.run(cancel, within: wait)) == nil {
                // Once more on a new connection, in case it was only the
                // old one that had gone.
                await shells.reconnect()
                guard (try? await shells.sender.run(cancel, within: wait)) != nil else { return .outOfReach }
            }
            if case .finished? = try? await poll(job.id, on: shells.sender) {
                _ = try? await shells.sender.run(DirectTransferScripts.cleanUp(jobID: job.id), within: wait)
                return .hadFinished
            }
            // The receiving end deletes what it has when it's cut off. This
            // is for when it couldn't, once it has had time to try.
            try? await Task.sleep(for: .seconds(1))
            _ = try? await shells.receiver.run(DirectTransferScripts.removePartialFolder(partialPath: partial), within: wait)
            _ = try? await shells.sender.run(DirectTransferScripts.cleanUp(jobID: job.id), within: wait)
            return .stopped
        }
        // One that couldn't be stopped stays remembered, so the next try
        // picks it up rather than starting a second beside it.
        if outcome != .outOfReach { running = nil }
        return outcome
    }

    /// Removes a finished copy's log and other files from the source.
    private func forget(_ job: (id: String, total: Int64), _ shells: Shells) async {
        let sender = shells.sender
        _ = await Self.regardless { [wait] in try? await sender.run(DirectTransferScripts.cleanUp(jobID: job.id), within: wait) }
        running = nil
    }

    /// Runs `work` to its end even when the task asking has been cancelled.
    private static func regardless<Result: Sendable>(_ work: @escaping @MainActor () async -> Result) async -> Result {
        await Task { await work() }.value
    }

    // MARK: - Before a copy

    /// Asks the source machine whether it can do the copy: the file or
    /// folder is there, and it can sign in to the destination.
    ///
    /// With `measuring` off it doesn't add up a folder's size, which a copy
    /// needs but a question about one doesn't, and which can take a while.
    static func check(_ request: Request, on sender: MachineShell, measuring: Bool = true) async throws -> Check {
        // Signing in is tried at each of the destination's addresses, which
        // takes a while when some don't answer. Adding up a big folder takes
        // as long as it takes.
        let addresses = request.route?.candidateHosts.count ?? 0
        let limit: Duration? = measuring ? nil : MachineShell.usualWait + .seconds(15 * addresses)
        let output = try await sender.run(DirectTransferScripts.check(
            sourcePath: request.sourcePath,
            destination: request.route,
            isFolder: request.isFolder,
            destinationFolder: request.destinationFolder,
            measuring: measuring
        ), within: limit)
        let result = DirectTransferScripts.fields(output)
        // Every check says what system it ran on. Nothing at all means the
        // script didn't run: no `sh`, or not a Unix machine.
        guard result["os"] != nil else {
            throw DirectCopyError(noShell(on: request.source.name))
        }

        var check = Check()
        check.isMac = result["os"]?.first == "Darwin"
        check.sourceIsThere = result["source"]?.first == "ok"
        check.host = result["host"]?.first
        check.bytes = result["bytes"]?.first.flatMap { Int64($0) }
        check.realPath = result["real"]?.first
        check.canPackFolders = result["tar"]?.first != "missing"
        check.isInsideItself = result["inside"]?.first == "yes"
        switch result["login"]?.first {
        case "ok": check.login = .ok
        case "nossh": check.login = .noSSH
        default: check.login = .failed((result["detail"] ?? []).filter { !$0.isEmpty })
        }
        return check
    }

    /// Why a copy can't go ahead, in words, or nil when it can.
    static func problem(in check: Check, for request: Request) -> String? {
        let source = request.source.name
        guard check.sourceIsThere else {
            return "Couldn't find it on \(source). Looked for it at \(request.sourcePath)."
                + (check.isMac ? "\n\n" + macDiskAccessHint : "")
        }
        switch check.login {
        case .ok:
            break
        case .noSSH:
            return "The ssh command isn't installed on \(source), so it can't send files itself."
        case .failed(let details):
            let said = details.joined(separator: "\n")
            return "\(source) couldn't sign in to \(request.destinationName)." + (said.isEmpty ? "" : "\n\n\(said)")
        }
        if check.isInsideItself {
            return "A folder can't be copied into itself."
        }
        if request.isFolder, !check.canPackFolders {
            return "The tar command isn't installed on \(source), so it can't send folders."
        }
        return nil
    }

    /// Lets the source sign in to the destination from now on: makes a key
    /// of its own on the source, if it hasn't one, and adds it to the
    /// destination's `~/.ssh/authorized_keys`.
    ///
    /// Only ever called after the person has been told exactly that and
    /// said yes.
    static func setUpKey(
        on sender: MachineShell,
        named sourceName: String,
        for receiver: MachineShell,
        named destinationName: String
    ) async throws {
        let made = DirectTransferScripts.fields(
            try await sender.run(
                DirectTransferScripts.makeKey(comment: DirectTransferScripts.keyComment(sourceName: sourceName)),
                within: MachineShell.usualWait
            )
        )
        guard let key = made["key"]?.first, DirectTransferScripts.isPlausiblePublicKey(key) else {
            throw DirectCopyError("Couldn't make a key on \(sourceName).")
        }
        let added = DirectTransferScripts.fields(
            try await receiver.run(DirectTransferScripts.authorize(publicKey: key), within: MachineShell.usualWait)
        )
        guard added["result"] != nil else {
            throw DirectCopyError("Couldn't add \(sourceName)'s key on \(destinationName).")
        }
    }

    /// Where a share is on its machine's own disk, as the machine has it
    /// set up, or nil if it couldn't say.
    static func folder(ofShare name: String, on shell: MachineShell) async throws -> String? {
        let output = try await shell.run(DirectTransferScripts.findShare(named: name), within: MachineShell.usualWait)
        return DirectTransferScripts.sharePath(named: name, in: output)
    }

    /// What kind of system a machine is, as `uname` has it: "Linux",
    /// "Darwin" for a Mac. Throws if it can't run the scripts a direct copy
    /// is made of, which is the first thing to know about it.
    static func system(of shell: MachineShell, named name: String) async throws -> String {
        let output = try await shell.run("echo \"os=$(uname -s)\"\nexit 0\n", within: MachineShell.usualWait)
        guard let system = DirectTransferScripts.fields(output)["os"]?.first, !system.isEmpty else {
            throw DirectCopyError(noShell(on: name))
        }
        return system
    }

    private static func noShell(on name: String) -> String {
        "\(name) didn't answer in a way Unibrow understands. Copying directly needs a Linux, macOS or other Unix machine with a standard shell."
    }

    /// What a machine makes of a folder that's about to be copied into.
    enum FolderState: Sendable, Equatable {
        case ok
        /// The folder's there, but whoever SSH signs in as can't add to it.
        case readOnly
        /// The folder's there, but whoever SSH signs in as isn't let into
        /// it: by its permissions, or by a Mac that keeps SSH out of it.
        case closed
        /// There's no such folder, or it doesn't hold what it should.
        case notThere
    }

    /// Looks at `folder` on a machine: that it's there, can be added to, and
    /// holds `names`, which is what it shows from elsewhere (over SMB, say).
    /// A folder a share was wrongly thought to be in fails the last of those.
    ///
    /// A few of the names are looked for, and half of those are enough: a
    /// share can show a name differently from how the disk has it, and
    /// things come and go.
    static func look(at folder: String, expecting names: [String], on shell: MachineShell) async throws -> FolderState {
        let sample = Array(names.filter(DirectTransferScripts.isSafeName).prefix(8))
        let result = DirectTransferScripts.fields(
            try await shell.run(DirectTransferScripts.lookFor(sample, in: folder), within: MachineShell.usualWait)
        )
        guard let state = result["folder"]?.first, state != "missing" else { return .notThere }
        if state == "closed" { return .closed }
        guard let found = result["found"]?.first.flatMap({ Int($0) }), found * 2 >= sample.count else { return .notThere }
        return state == "ok" ? .ok : .readOnly
    }

    /// macOS keeps SSH out of Documents, Desktop, Downloads and external
    /// drives unless Remote Login is given full disk access.
    static let macDiskAccessHint = "On a Mac, SSH can only reach some folders (like Documents, Desktop and external drives) with System Settings → General → Sharing → Remote Login → ⓘ → Allow full disk access for remote users turned on."
}

/// The two machines' shells, open for one copy. On the same machine, the one
/// shell is both.
@MainActor
private final class Shells {
    private let request: DirectCopy.Request
    private var opened: (sender: MachineShell, receiver: MachineShell?)?
    private var lastReceiverTry = ContinuousClock.now
    private let receiverRetryGap: Duration

    init(_ request: DirectCopy.Request, receiverRetryGap: Duration) {
        self.request = request
        self.receiverRetryGap = receiverRetryGap
    }

    var sender: MachineShell {
        opened?.sender ?? Self.closed
    }

    /// The machine it goes to. Never the sender standing in for a receiver
    /// that couldn't be reached: what's asked of this deletes things.
    var receiver: MachineShell {
        guard request.destination != nil else { return sender }
        return opened?.receiver ?? Self.closed
    }

    func open() async throws {
        let sender = try await Self.open(request.source)
        opened = (sender, nil)
        if let destination = request.destination {
            opened?.receiver = try await Self.open(destination)
        }
    }

    func close() {
        opened?.sender.close()
        opened?.receiver?.close()
        opened = nil
    }

    /// Both again, on new connections. One that can't be made stays closed,
    /// and what's asked of it fails until the next try.
    func reconnect() async {
        close()
        try? await open()
    }

    /// The receiving end again, if it's a machine of its own. Not more than
    /// every few seconds (`receiverRetryGap`): this is asked for on every
    /// look at the progress.
    func reconnectReceiver() async {
        guard let destination = request.destination, opened != nil,
              ContinuousClock.now - lastReceiverTry > receiverRetryGap else { return }
        lastReceiverTry = .now
        opened?.receiver?.close()
        opened?.receiver = try? await Self.open(destination)
    }

    private static let closed = MachineShell(
        run: { _ in throw DirectCopyError("The connection to the machine was lost.") },
        close: {}
    )

    /// Opens a shell, giving up as soon as this task is cancelled, or when
    /// the machine has taken a minute over it, rather than when it finally
    /// answers (or doesn't). A shell that turns up after that is closed.
    private static func open(_ connector: ShellConnector) async throws -> MachineShell {
        try await Waiting.wait(atMost: .seconds(60), for: connector.open) { late in late.close() }
    }
}

/// Why a direct copy couldn't be done, in words for a person.
nonisolated struct DirectCopyError: LocalizedError, Equatable {
    let message: String
    /// The machine couldn't be reached, so the copy it was doing wasn't
    /// stopped and may yet finish. Not the same as a copy that failed, or
    /// one that was stopped.
    let mayStillBeGoing: Bool

    init(_ message: String, mayStillBeGoing: Bool = false) {
        self.message = message
        self.mayStillBeGoing = mayStillBeGoing
    }

    var errorDescription: String? { message }
}
