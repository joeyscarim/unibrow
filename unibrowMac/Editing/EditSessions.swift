import AppKit
import Combine
import Foundation

/// Files from a server that are open in another app on this Mac.
///
/// Opening one downloads a copy into the app's temporary space and hands it
/// to the other app. The copy is checked once a second, and when a save has
/// settled it's uploaded over the file on the server. If the server's file
/// changed in the meantime, nothing is uploaded until the person says which
/// one to keep.
@MainActor
final class EditSessions: ObservableObject {
    struct Session: Identifiable {
        enum State: Equatable {
            /// Waiting for a save.
            case watching
            case uploading
            case uploaded(Date)
            case failed(String)
            /// The server's copy changed since it was opened.
            case changedOnServer
        }

        let id = UUID()
        let name: String
        let localURL: URL
        let remotePath: String
        let connector: PlaceConnector
        /// The machine it came from, for the list.
        let placeName: String
        /// The app it was handed to, when known.
        var appName: String?
        var state: State = .watching
        /// The copy on this Mac as it was when downloaded or last uploaded.
        var synced: FileStamp
        /// The copy as it was a second ago, to see when a save has settled.
        var lastSeen: FileStamp
        /// A save that was tried and didn't upload, so it isn't tried again
        /// every second.
        var attempted: FileStamp?
        /// The server's copy as it was when downloaded or last uploaded.
        var remote: FileStamp
    }

    @Published private(set) var sessions: [Session] = []

    /// Stands in for handing a file to another app, so this can be tried
    /// without one opening. Gets the copy and the app chosen for it.
    var handOff: ((URL, URL?) async throws -> Void)?

    private let queue: TransferQueue
    private var timer: Timer?

    init(queue: TransferQueue) {
        self.queue = queue
    }

    /// Downloads `entry` and opens it in `application`, or in whatever
    /// usually opens that kind of file.
    func open(_ entry: RemoteFileEntry, from connector: PlaceConnector, placeName: String, with application: URL?) async throws {
        // Already open: bring it forward rather than making a second copy
        // that would upload over the first.
        if let existing = sessions.first(where: { $0.connector.key == connector.key && $0.remotePath == entry.path }) {
            try await hand(existing.localURL, to: application)
            return
        }

        let fetched = try await TemporaryCopy.fetch(entry, from: connector, under: TemporaryFiles.editing, forPreview: false)
        guard let stamp = FileStamp(fileAt: fetched.url) else {
            throw EditError.copyMissing
        }
        do {
            try await hand(fetched.url, to: application)
        } catch {
            Self.removeCopy(at: fetched.url)
            throw error
        }

        let opener = application ?? NSWorkspace.shared.urlForApplication(toOpen: fetched.url)
        sessions.append(Session(
            name: entry.name,
            localURL: fetched.url,
            remotePath: entry.path,
            connector: connector,
            placeName: placeName,
            appName: opener.map(FileKinds.appName),
            synced: stamp,
            lastSeen: stamp,
            remote: FileStamp(fetched.entry)
        ))
        startWatching()
    }

    /// Stops watching a file and deletes the copy on this Mac. Changes not
    /// saved yet in the other app are not uploaded.
    func stop(_ id: Session.ID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let session = sessions.remove(at: index)
        Self.removeCopy(at: session.localURL)
        if sessions.isEmpty { stopWatching() }
    }

    /// Uploads over the server's copy even though it changed there too.
    func replaceServerCopy(_ id: Session.ID) {
        upload(id, evenIfChangedOnServer: true)
    }

    /// Tries an upload that failed again.
    func tryAgain(_ id: Session.ID) {
        upload(id, evenIfChangedOnServer: false)
    }

    /// Brings the file forward in the app it's open in.
    func show(_ id: Session.ID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        NSWorkspace.shared.open(session.localURL)
    }

    // MARK: - Watching

    private func startWatching() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        for index in sessions.indices {
            let session = sessions[index]
            guard session.state != .uploading, session.state != .changedOnServer,
                  let now = FileStamp(fileAt: session.localURL) else { continue }
            // Only when it changed: every write tells the windows watching.
            defer { if session.lastSeen != now { sessions[index].lastSeen = now } }
            // Saved, and the same for a second: the other app has finished writing.
            guard now != session.synced, now != session.attempted, now == session.lastSeen else { continue }
            upload(session.id, evenIfChangedOnServer: false)
        }
    }

    private func upload(_ id: Session.ID, evenIfChangedOnServer: Bool) {
        guard let session = sessions.first(where: { $0.id == id }), session.state != .uploading,
              let saved = FileStamp(fileAt: session.localURL) else { return }
        update(id) {
            $0.state = .uploading
            $0.attempted = saved
        }

        Task {
            do {
                if !evenIfChangedOnServer {
                    // Someone else may have changed it since it was opened.
                    let current = try await Self.stamp(of: session.remotePath, through: session.connector)
                    if let current, current != session.remote {
                        update(id) { $0.state = .changedOnServer }
                        return
                    }
                }

                let job = TransferJob(
                    request: .init(
                        source: .localFolder(session.localURL.deletingLastPathComponent(), name: "This Mac"),
                        sourcePath: "/" + session.localURL.lastPathComponent,
                        destination: session.connector,
                        destinationPath: session.remotePath,
                        replaceExisting: true
                    ),
                    direction: .upload
                )
                queue.add(job)
                switch await job.waitUntilOver() {
                case .finished:
                    let remote = (try? await Self.stamp(of: session.remotePath, through: session.connector)) ?? nil
                    update(id) {
                        $0.synced = saved
                        $0.attempted = nil
                        if let remote { $0.remote = remote }
                        $0.state = .uploaded(Date())
                    }
                case .failed(let message):
                    update(id) { $0.state = .failed(message) }
                default:
                    update(id) { $0.state = .failed("The upload was cancelled.") }
                }
            } catch {
                update(id) { $0.state = .failed(FileErrorMessage.describe(error)) }
            }
        }
    }

    private func update(_ id: Session.ID, _ change: (inout Session) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[index])
    }

    /// The file on the server as it is now, or nil if it's gone.
    private static func stamp(of path: String, through connector: PlaceConnector) async throws -> FileStamp? {
        let fileSystem = try await connector.open()
        do {
            let entry = try await fileSystem.entry(at: path)
            await fileSystem.close()
            return entry.map(FileStamp.init)
        } catch {
            await fileSystem.close()
            throw error
        }
    }

    // MARK: - Helpers

    private func hand(_ url: URL, to application: URL?) async throws {
        if let handOff {
            try await handOff(url, application)
        } else if let application {
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                throw EditError.couldNotOpen(reason: error.localizedDescription)
            }
        } else if !NSWorkspace.shared.open(url) {
            throw EditError.noApplication
        }
    }

    private static func removeCopy(at url: URL) {
        TemporaryFiles.removeCopy(at: url, under: TemporaryFiles.editing)
    }
}

nonisolated enum EditError: LocalizedError {
    case copyMissing
    case noApplication
    case couldNotOpen(reason: String)

    var errorDescription: String? {
        switch self {
        case .copyMissing:
            "The copy made to open it went missing."
        case .noApplication:
            "No app on this Mac is set to open this kind of file. Choose one with Open With."
        case .couldNotOpen(let reason):
            "The app couldn't open it.\n\n\(reason)"
        }
    }
}
