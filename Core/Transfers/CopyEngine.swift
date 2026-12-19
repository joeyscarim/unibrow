import Foundation

/// Copies a file or a folder from one file system to another: an upload, a
/// download, or straight between two servers. It only uses `RemoteFileSystem`,
/// so every pairing of SMB, SFTP and a folder on this device works the same.
///
/// A file is written under a hidden temporary name next to where it's going
/// and renamed into place once it's all there, so a copy that's cancelled or
/// fails never leaves half a file under the real name, and a file being
/// replaced stays as it was until its replacement has fully arrived.
nonisolated enum CopyEngine {
    struct Request: Sendable {
        let source: any RemoteFileSystem
        /// The file or folder to copy, as its file system describes it now.
        let sourceEntry: RemoteFileEntry
        let destination: any RemoteFileSystem
        /// Where the copy goes, name included.
        let destinationPath: String
        /// For a file: replace one already there. For a folder: copy into one
        /// already there, replacing files inside that have the same names and
        /// leaving everything else in it alone.
        let replaceExisting: Bool
    }

    /// Copies what `request` describes, off the main thread.
    ///
    /// Throws when the copy couldn't start or had to stop (cancelled, lost
    /// connection, a single file that failed). In a folder, a file that can't
    /// be copied is noted in `progress` and the rest carries on.
    @concurrent
    static func run(_ request: Request, progress: TransferProgress) async throws {
        try Task.checkCancellation()
        let entry = request.sourceEntry
        let destinationName = RemotePath.name(of: request.destinationPath)
        guard RemotePath.isSafeName(destinationName) else { throw CopyError.unsafeName(destinationName) }
        // Said before anything is sent, if the other end can't hold this
        // name. The form it hands back isn't used here: whoever chose the
        // path chose how it's written.
        _ = try request.destination.nameForNewItem(destinationName)
        guard !entry.isSpecial else { throw CopyError.notCopyable(entry.name) }

        if entry.isDirectory {
            try await copyFolder(request, progress: progress)
            return
        }

        var knownSize = entry.size
        if mayBeLinkNotFollowed(entry) {
            switch try await whatLinkLeadsTo(entry.path, on: request.source) {
            case .nothing: throw CopyError.sourceMissing(entry.name)
            case .folder: throw CopyError.linkToFolder(entry.name)
            case .file(let size): knownSize = size
            }
        }
        let size = try await size(of: entry.path, known: knownSize, on: request.source)
        progress.setTotals(files: 1, bytes: size)
        guard !progress.hasCopied(entry.path) else {
            progress.countAlreadyCopied(bytes: size)
            return
        }
        progress.begin(entry.name)
        try await copyFile(
            from: request.source, at: entry.path, size: size, modified: entry.modificationDate,
            to: request.destination, at: request.destinationPath,
            replaceExisting: request.replaceExisting, progress: progress
        )
        progress.finishFile(entry.path)
    }

    // MARK: - Folders

    private struct PlannedFolder {
        let source: String
        let destination: String
    }

    private struct PlannedFile {
        let source: String
        let destination: String
        let name: String
        let size: Int64?
        let modified: Date?
    }

    private static func copyFolder(_ request: Request, progress: TransferProgress) async throws {
        // Count first, so the progress bar means something.
        var folders: [PlannedFolder] = []
        var files: [PlannedFile] = []
        var unread: [PlannedFolder] = [PlannedFolder(source: request.sourceEntry.path, destination: request.destinationPath)]
        var nextUnread = 0

        while nextUnread < unread.count {
            try Task.checkCancellation()
            let folder = unread[nextUnread]
            nextUnread += 1

            let entries: [RemoteFileEntry]
            do {
                entries = try await request.source.contentsOfDirectory(at: folder.source)
            } catch {
                // The top folder has to be readable; one further in is a problem to note.
                if error.endsTransfer || nextUnread == 1 { throw error }
                progress.addProblem(folder.source, error)
                continue
            }

            for entry in entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                // Another transfer's unfinished file isn't part of the folder.
                if PartialFile.isPartialName(entry.name) { continue }
                // Paths are built here from the name alone, so nothing a
                // server says can point outside the folder being copied.
                let source = RemotePath.join(folder.source, entry.name)
                guard RemotePath.isSafeName(entry.name) else {
                    progress.addProblem(source, CopyError.unsafeName(entry.name))
                    continue
                }
                // A link to a folder could lead anywhere, even back up to
                // this folder and round again.
                if entry.isSpecial || (entry.isDirectory && entry.isSymbolicLink) {
                    progress.addSkipped()
                    continue
                }
                // What it's called at the other end, which may not be able
                // to hold this name at all.
                let destinationName: String
                do {
                    destinationName = try request.destination.nameForNewItem(entry.name)
                } catch {
                    progress.addProblem(source, error)
                    continue
                }
                var size = entry.size
                if mayBeLinkNotFollowed(entry) {
                    do {
                        switch try await whatLinkLeadsTo(source, on: request.source) {
                        case .nothing:
                            progress.addProblem(source, CopyError.sourceMissing(entry.name))
                            continue
                        case .folder:
                            progress.addSkipped()
                            continue
                        case .file(let actual):
                            size = actual
                        }
                    } catch {
                        if error.endsTransfer { throw error }
                        progress.addProblem(source, error)
                        continue
                    }
                }
                let destination = RemotePath.join(folder.destination, destinationName)
                if entry.isDirectory {
                    let planned = PlannedFolder(source: source, destination: destination)
                    folders.append(planned)
                    unread.append(planned)
                } else {
                    files.append(PlannedFile(
                        source: source, destination: destination, name: entry.name,
                        size: size, modified: entry.modificationDate
                    ))
                }
            }
            progress.found(files: files.count)
        }
        progress.setTotals(files: files.count, bytes: files.reduce(0) { $0 + ($1.size ?? 0) })

        // The folder itself. A try before this one may have made it already.
        try await makeFolder(
            at: request.destinationPath, on: request.destination,
            mayExist: request.replaceExisting || progress.isDestinationFolderMade
        )
        progress.madeDestinationFolder()

        // Folders inside it, each after the one that holds it. If one can't be
        // made, what goes in it is left out and counted as one problem.
        var blocked: Set<String> = []
        for folder in folders {
            try Task.checkCancellation()
            if blocked.contains(RemotePath.parent(of: folder.destination)) {
                blocked.insert(folder.destination)
                continue
            }
            do {
                try await makeFolder(at: folder.destination, on: request.destination, mayExist: true)
            } catch {
                if error.endsTransfer { throw error }
                blocked.insert(folder.destination)
                progress.addProblem(folder.source, error)
            }
        }

        // Where this copy has already sent a file, with capitals ignored.
        var sentTo: Set<String> = []
        for file in files {
            try Task.checkCancellation()
            if blocked.contains(RemotePath.parent(of: file.destination)) { continue }
            let isSecondWithItsName = !sentTo.insert(file.destination.lowercased()).inserted
            if progress.hasCopied(file.source) {
                progress.countAlreadyCopied(bytes: file.size ?? 0)
                continue
            }
            progress.begin(file.name)
            do {
                let size = try await size(of: file.source, known: file.size, on: request.source)
                // In a folder that's new, nothing should be in the way. If
                // something is, it's two names this disk can't tell apart
                // ("a.txt" and "A.txt"): better to say so than to pick one.
                // The same goes when copying into a folder that's already
                // there, where the second would otherwise quietly replace
                // the first, so the second of a pair never replaces anything.
                try await copyFile(
                    from: request.source, at: file.source, size: size, modified: file.modified,
                    to: request.destination, at: file.destination,
                    replaceExisting: request.replaceExisting && !isSecondWithItsName, progress: progress
                )
                progress.finishFile(file.source)
            } catch {
                if error.endsTransfer || Task.isCancelled { throw error }
                progress.addProblem(file.source, error)
            }
        }
    }

    private enum LinkTarget {
        case nothing
        case folder
        case file(size: Int64?)
    }

    /// A share lists a link without saying what it leads to: no size, and
    /// "not a folder" whether it leads to one or not. Copied as listed, it
    /// would arrive as an empty file and count as done.
    private static func mayBeLinkNotFollowed(_ entry: RemoteFileEntry) -> Bool {
        entry.isSymbolicLink && !entry.isDirectory && (entry.size ?? 0) == 0
    }

    /// Looks at what's really behind a link listed with nothing in it. Throws
    /// if it can't be opened, which is what a link the server won't follow
    /// does, where an empty file just reads as empty.
    private static func whatLinkLeadsTo(_ path: String, on source: any RemoteFileSystem) async throws -> LinkTarget {
        guard let now = try await source.entry(at: path) else { return .nothing }
        if now.isDirectory { return .folder }
        let start = try await source.read(path, range: 0..<1)
        if let size = now.size, size > 0 { return .file(size: size) }
        guard !start.isEmpty else { return .file(size: 0) }
        // There's something in it after all, so ask again how much.
        let size = try await source.size(of: path)
        guard size > 0 else { throw CopyError.sourceChanged(RemotePath.name(of: path)) }
        return .file(size: size)
    }

    /// Makes the folder at `path` unless it's already there.
    private static func makeFolder(at path: String, on fileSystem: any RemoteFileSystem, mayExist: Bool) async throws {
        let name = RemotePath.name(of: path)
        if let existing = try await fileSystem.entry(at: path) {
            guard existing.isDirectory else { throw CopyError.fileInTheWay(name) }
            guard mayExist else { throw CopyError.alreadyExists(name) }
            return
        }
        try await fileSystem.createDirectory(at: path)
    }

    private static func size(of path: String, known: Int64?, on fileSystem: any RemoteFileSystem) async throws -> Int64 {
        if let known { return known }
        return try await fileSystem.size(of: path)
    }

    // MARK: - One file

    /// Copies one file of `size` bytes, counting what's been written in
    /// `progress` as it goes.
    private static func copyFile(
        from source: any RemoteFileSystem,
        at sourcePath: String,
        size: Int64,
        modified: Date?,
        to destination: any RemoteFileSystem,
        at destinationPath: String,
        replaceExisting: Bool,
        progress: TransferProgress
    ) async throws {
        let name = RemotePath.name(of: destinationPath)
        let partialPath = RemotePath.join(RemotePath.parent(of: destinationPath), PartialFile.name(for: name))

        // Checked before sending anything, so a copy that can't land fails
        // straight away rather than after the whole file has been sent.
        let existing = try await destination.entry(at: destinationPath)
        if let existing {
            guard replaceExisting else { throw CopyError.alreadyExists(name) }
            guard !existing.isDirectory else { throw CopyError.folderInTheWay(name) }
        }

        var written: Int64 = 0
        var writer: (any RemoteFileWriter)?
        do {
            let opened = try await destination.openForWriting(partialPath, replacing: existing == nil ? nil : destinationPath)
            writer = opened
            try await pump(from: source, at: sourcePath, size: size, into: opened) { bytes in
                written += bytes
                progress.addBytes(bytes)
            }
            writer = nil
            try await opened.close()
            try Task.checkCancellation()

            // Make sure it all arrived before touching what it replaces.
            guard let landed = try await destination.entry(at: partialPath) else {
                throw CopyError.incomplete(name)
            }
            if let landedSize = landed.size, landedSize != size {
                throw CopyError.incomplete(name)
            }

            // The swap runs to the end even if the copy is cancelled right
            // now: stopping halfway would leave the old file gone and the new
            // one under its temporary name.
            let replacesExisting = existing != nil
            try await Task.detached {
                var removedOriginal = false
                if replacesExisting {
                    do {
                        try await destination.removeFile(at: destinationPath)
                        removedOriginal = true
                    } catch let error where error.isFileNotFound {
                        // Someone else removed it meanwhile; nothing left to replace.
                    } catch let error where error.endsTransfer {
                        // The connection went while the server was deleting
                        // the old file, so there's no telling whether it
                        // did. Deleting the new copy now could leave neither.
                        throw CopyError.interruptedWhileReplacing(name: name, temporaryName: RemotePath.name(of: partialPath))
                    }
                }
                do {
                    try await destination.moveItem(at: partialPath, to: destinationPath)
                } catch {
                    guard removedOriginal else { throw error }
                    // The old file is gone and the new one is whole, just
                    // under its temporary name. Keep it and say where it is.
                    throw CopyError.leftUnderTemporaryName(name: name, temporaryName: RemotePath.name(of: partialPath))
                }
            }.value
        } catch {
            progress.addBytes(-written)
            if case CopyError.leftUnderTemporaryName = error { throw error }
            if case CopyError.interruptedWhileReplacing = error { throw error }
            await discard(partialPath, writer: writer, on: destination)
            throw error
        }

        // The date is a nicety: a server that won't set it still has the file.
        if let modified {
            try? await destination.setModificationDate(modified, of: destinationPath)
        }
    }

    /// Reads the file a piece at a time and hands each piece to `writer`, with
    /// the next read already under way while a piece is written.
    private static func pump(
        from source: any RemoteFileSystem,
        at path: String,
        size: Int64,
        into writer: any RemoteFileWriter,
        wrote: (Int64) -> Void
    ) async throws {
        guard size > 0 else { return }
        var sizer = PieceSizer()

        func startReading(at offset: Int64) -> (task: Task<Data, Error>, length: Int64) {
            let length = min(sizer.size, size - offset)
            return (Task { try await source.read(path, range: offset..<(offset + length)) }, length)
        }

        var offset: Int64 = 0
        var reading: (task: Task<Data, Error>, length: Int64)? = startReading(at: 0)
        do {
            while let current = reading {
                let started = ContinuousClock.now
                // Cancelling the copy has to reach the read, which isn't a
                // child of this task.
                let data = try await withTaskCancellationHandler {
                    try await current.task.value
                } onCancel: {
                    current.task.cancel()
                }
                reading = nil
                try Task.checkCancellation()
                // The size was read a moment ago; a short piece means the
                // file changed under the copy.
                guard Int64(data.count) == current.length else { throw CopyError.sourceChanged(RemotePath.name(of: path)) }

                let nextOffset = offset + current.length
                if nextOffset < size {
                    reading = startReading(at: nextOffset)
                }
                try await writer.write(data, at: offset)
                offset = nextOffset
                wrote(current.length)
                sizer.record(elapsed: ContinuousClock.now - started)
            }
        } catch {
            // Don't leave a read running against a connection about to close.
            if let reading {
                reading.task.cancel()
                _ = try? await reading.task.value
            }
            throw error
        }
    }

    /// Closes and deletes an unfinished file. Runs to the end even when the
    /// copy was cancelled, which is the usual reason it's needed.
    private static func discard(_ partialPath: String, writer: (any RemoteFileWriter)?, on destination: any RemoteFileSystem) async {
        await Task.detached {
            try? await writer?.close()
            try? await destination.removeFile(at: partialPath)
        }.value
    }
}

/// How much to read and write at a time. Starts small so a slow connection
/// shows progress and stops quickly, and grows on a fast one, where bigger
/// pieces mean fewer round trips (SMB reopens the file for each piece).
nonisolated struct PieceSizer {
    static let smallest: Int64 = 256 * 1024
    static let largest: Int64 = 16 * 1024 * 1024

    private(set) var size: Int64 = 1024 * 1024

    /// `elapsed` is how long the last piece took to read and write.
    mutating func record(elapsed: Duration) {
        if elapsed < .milliseconds(500) {
            size = min(size * 2, Self.largest)
        } else if elapsed > .seconds(3) {
            size = max(size / 2, Self.smallest)
        }
    }
}

/// The hidden name a file is written under until it's complete.
nonisolated enum PartialFile {
    static let suffix = ".unibrow-partial"

    /// ".photo.jpg.unibrow-partial" for "photo.jpg". The same every time, so
    /// trying again writes over what a failed try left rather than adding to it.
    static func name(for name: String) -> String {
        // "._name" is what a Mac calls the file it keeps a file's extras in on
        // a disk with nowhere else for them. Servers set up for Macs hide
        // names like that or refuse to make them, so a name that starts with
        // "_" gets something in between.
        let partial = (name.hasPrefix("_") ? ".~" : ".") + name + suffix
        // Most disks stop at 255 bytes a name.
        guard partial.utf8.count > 255 else { return partial }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return "." + String(hash, radix: 16) + suffix
    }

    static func isPartialName(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(suffix)
    }
}

nonisolated enum CopyError: LocalizedError, Equatable {
    case alreadyExists(String)
    case folderInTheWay(String)
    case fileInTheWay(String)
    case sourceMissing(String)
    case sourceChanged(String)
    case incomplete(String)
    case leftUnderTemporaryName(name: String, temporaryName: String)
    case interruptedWhileReplacing(name: String, temporaryName: String)
    case unsafeName(String)
    case notCopyable(String)
    case linkToFolder(String)

    var errorDescription: String? {
        switch self {
        case .alreadyExists(let name):
            "“\(name)” is already there."
        case .folderInTheWay(let name):
            "There's a folder named “\(name)” where the file would go."
        case .fileInTheWay(let name):
            "There's a file named “\(name)” where the folder would go."
        case .sourceMissing(let name):
            "“\(name)” isn't there any more."
        case .sourceChanged(let name):
            "“\(name)” changed while it was being copied. Try again."
        case .incomplete(let name):
            "“\(name)” didn't arrive in full, so nothing was changed. Try again."
        case .leftUnderTemporaryName(let name, let temporaryName):
            "The new “\(name)” arrived but couldn't be given its name. It's next to where it belongs, as “\(temporaryName)”."
        case .interruptedWhileReplacing(let name, let temporaryName):
            "The connection was lost while “\(name)” was being replaced. The new copy arrived in full and is beside it as “\(temporaryName)”. The old one may or may not still be there. Trying again finishes the job."
        case .unsafeName(let name):
            "“\(name)” isn't a name a file can have here."
        case .notCopyable(let name):
            "“\(name)” isn't a file or a folder, so it can't be copied."
        case .linkToFolder(let name):
            "“\(name)” is a link to a folder, so it wasn't copied."
        }
    }
}
