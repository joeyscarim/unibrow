import AppKit
import UniformTypeIdentifiers

/// What the file list says about a file: its kind in words, its icon, its
/// size and its date.
@MainActor
enum FileKinds {
    private static var kinds: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static func kind(of entry: RemoteFileEntry) -> String {
        if entry.isDirectory { return "Folder" }
        if entry.isSpecial { return "Special File" }
        let ext = MediaFileTypes.fileExtension(entry.name)
        if let known = kinds[ext] { return known }
        // The Mac's own words for the type start small ("text", "PNG image").
        let described = type(for: ext)?.localizedDescription.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let kind = described ?? (ext.isEmpty ? "Document" : "\(ext.uppercased()) File")
        kinds[ext] = kind
        return kind
    }

    static func icon(for entry: RemoteFileEntry) -> NSImage {
        let key = entry.isDirectory ? "/folder" : MediaFileTypes.fileExtension(entry.name)
        if let known = icons[key] { return known }
        let icon = NSWorkspace.shared.icon(for: entry.isDirectory ? .folder : (type(for: key) ?? .data))
        icons[key] = icon
        return icon
    }

    /// The type a file's extension stands for, when the Mac knows it.
    static func type(for fileExtension: String) -> UTType? {
        guard !fileExtension.isEmpty, let type = UTType(filenameExtension: fileExtension), !type.isDynamic else {
            return nil
        }
        return type
    }

    /// An app's name as people know it: "TextEdit", not "TextEdit.app".
    static func appName(at url: URL) -> String {
        let shown = FileManager.default.displayName(atPath: url.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    static func size(_ bytes: Int64) -> String {
        sizeFormatter.string(fromByteCount: bytes)
    }

    static func date(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }
}

/// A file's size and date, to tell whether it changed.
nonisolated struct FileStamp: Equatable, Sendable {
    var size: Int64
    var modified: Date

    init(size: Int64, modified: Date) {
        self.size = size
        self.modified = modified
    }

    init(_ entry: RemoteFileEntry) {
        size = entry.size ?? -1
        modified = entry.modificationDate ?? .distantPast
    }

    /// The file at `url` on this Mac, or nil if it isn't there.
    init?(fileAt url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            return nil
        }
        self.size = size.int64Value
        self.modified = modified
    }
}

/// Copies of files on a server, made in the app's temporary space so Quick
/// Look or another app can open them.
nonisolated enum TemporaryCopy {
    struct Fetched: Sendable {
        let url: URL
        /// The file on the server as it was when copied.
        let entry: RemoteFileEntry
    }

    /// Downloads one file into a new folder of its own under `root`, over a
    /// connection of its own.
    ///
    /// For a preview, a web page, SVG, saved page or link file gets ".txt" on
    /// the end, and so does a file of no known type whose start reads as
    /// text, so Quick Look shows what's written in it rather than opening it
    /// as a page. Every other file keeps its name, and Quick Look shows it the
    /// way Finder would.
    static func fetch(
        _ entry: RemoteFileEntry,
        from connector: PlaceConnector,
        under root: URL,
        forPreview: Bool,
        progress: TransferProgress = TransferProgress()
    ) async throws -> Fetched {
        let source = try await connector.open()
        do {
            let fetched = try await fetch(entry, on: source, under: root, forPreview: forPreview, progress: progress)
            await source.close()
            return fetched
        } catch {
            await source.close()
            throw error
        }
    }

    private static func fetch(
        _ entry: RemoteFileEntry,
        on source: any RemoteFileSystem,
        under root: URL,
        forPreview: Bool,
        progress: TransferProgress
    ) async throws -> Fetched {
        guard RemotePath.isSafeName(entry.name) else { throw CopyError.unsafeName(entry.name) }
        guard let current = try await source.entry(at: entry.path) else {
            throw CopyError.sourceMissing(entry.name)
        }
        guard !current.isDirectory, !current.isSpecial else { throw CopyError.notCopyable(entry.name) }

        var name = entry.name
        if forPreview {
            var asText = false
            switch FilePreview.kind(for: entry.name) {
            case .text:
                asText = true
            case .sniff:
                let size = current.size ?? 0
                if size <= FilePreview.maxSniffedSize {
                    let start = try await source.read(entry.path, range: 0..<min(4096, size))
                    asText = FilePreview.looksLikeText(start)
                }
            case .native, nil:
                // Documents, photos, videos, archives and the rest are shown
                // the way Finder shows them.
                break
            }
            // Except a saved page or a link file, whatever the above made of it.
            if FilePreview.opensAsWebPage(entry.name) {
                asText = true
            }
            name = FilePreview.safeFileName(entry.name, asText: asText)
        }

        let folder = try TemporaryFiles.makeFolder(under: root)
        do {
            try await CopyEngine.run(
                CopyEngine.Request(
                    source: source,
                    sourceEntry: current,
                    destination: LocalFileSystem(rootURL: folder),
                    destinationPath: "/" + name,
                    replaceExisting: false
                ),
                progress: progress
            )
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Fetched(url: folder.appendingPathComponent(name), entry: current)
    }
}
