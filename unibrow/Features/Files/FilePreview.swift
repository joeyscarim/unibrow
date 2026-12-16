import Combine
import Foundation
import UniformTypeIdentifiers

/// Files that aren't photos or videos, opened in Quick Look: PDFs, text and
/// code, Office and iWork documents, audio, and photo formats the gallery
/// doesn't show (HEIC, TIFF, RAW…).
///
/// Quick Look needs a file on the phone, so the file is downloaded first into
/// its own folder under tmp/Previews, protected so it can't be read while the
/// phone is locked, and deleted as soon as the preview closes (and anything
/// left over at the next launch).
///
/// Web pages and SVGs are shown as their source text, never rendered, so a
/// file from a server can't run scripts or load anything from the internet.
nonisolated enum FilePreview {
    enum Kind: Equatable {
        /// Quick Look shows the file as it is.
        case native
        /// Shown as plain text: saved with ".txt" on the end.
        case text
        /// No known type: the first few KB decide whether it's text.
        case sniff
    }

    /// Files without a known type are only checked for text up to this size,
    /// since logs and config files are small and a big unknown file is
    /// almost always binary.
    static let maxSniffedSize: Int64 = 20 * 1024 * 1024

    private static let documentExtensions: Set<String> = [
        "pdf", "rtf",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "pages", "numbers", "key",
        "usdz", "reality",
    ]

    /// Photos Quick Look shows that the gallery doesn't.
    private static let imageExtensions: Set<String> = [
        "heic", "heif", "avif", "tif", "tiff", "bmp", "ico",
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2",
    ]

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac",
    ]

    /// Shown as source so nothing in them runs.
    private static let webExtensions: Set<String> = [
        "html", "htm", "xhtml", "shtml", "svg",
    ]

    /// How to open `name`, or nil to show its Info instead.
    static func kind(for name: String) -> Kind? {
        let ext = MediaFileTypes.fileExtension(name)
        if documentExtensions.contains(ext) || imageExtensions.contains(ext) || audioExtensions.contains(ext) {
            return .native
        }
        if webExtensions.contains(ext) {
            return .text
        }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext), !type.isDynamic else {
            // README, Makefile, .bashrc, app.conf…
            return .sniff
        }
        if type.conforms(to: .html) || type.conforms(to: .svg) {
            return .text
        }
        if type.conforms(to: .text) {
            return .native
        }
        // A known type that isn't text (a zip, a disk image…).
        return nil
    }

    /// Whether `bytes` (the start of a file) look like text: valid UTF-8 with
    /// no NUL bytes. A character cut off at the end is allowed.
    static func looksLikeText(_ bytes: Data) -> Bool {
        if bytes.isEmpty { return true }
        if bytes.contains(0) { return false }
        for trim in 0...3 where trim < bytes.count {
            if String(data: bytes.dropLast(trim), encoding: .utf8) != nil { return true }
        }
        return false
    }

    // MARK: Files on the phone

    static var rootDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Previews", isDirectory: true)
    }

    /// A name safe to use as one file in the preview folder: no slashes, and
    /// never "." or "..", so a server can't name a file to land elsewhere.
    static func safeFileName(_ name: String, asText: Bool) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\u{0}", with: "")
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            cleaned = "File"
        }
        // Leave room for ".txt" within the usual 255-byte limit.
        while cleaned.utf8.count > 240 {
            cleaned.removeFirst()
        }
        return asText ? cleaned + ".txt" : cleaned
    }

    /// Deletes one preview's folder.
    static func remove(_ fileURL: URL) {
        let folder = fileURL.deletingLastPathComponent()
        // Only ever delete inside the previews folder.
        guard folder.deletingLastPathComponent().standardizedFileURL == rootDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Deletes every downloaded preview, e.g. ones left by a crash.
    static func removeAll() {
        try? FileManager.default.removeItem(at: rootDirectory)
    }
}

/// Downloads a file for Quick Look, with progress, into a new protected folder.
@MainActor
final class FilePreviewDownload: ObservableObject {
    enum Failure: LocalizedError {
        case notEnoughSpace(needed: Int64)
        case notText

        var errorDescription: String? {
            switch self {
            case .notEnoughSpace(let needed):
                "There isn't enough free space on this iPhone to open this file (\(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)))."
            case .notText:
                "Unibrow can't preview this kind of file."
            }
        }
    }

    let item: SMBItem
    /// 0…1, or nil while the size isn't known.
    @Published private(set) var progress: Double?

    private static let chunkSize: Int64 = 1024 * 1024

    init(item: SMBItem) {
        self.item = item
    }

    /// Downloads the file and returns where it is. Throws `Failure.notText` for
    /// a file with no known type that turns out not to be text.
    func run(kind: FilePreview.Kind, store: SMBStore) async throws -> URL {
        let size: Int64
        if let known = item.size {
            size = known
        } else {
            size = try await store.fileSize(of: item)
        }

        var asText = kind == .text
        if kind == .sniff {
            guard size <= FilePreview.maxSniffedSize else { throw Failure.notText }
            let start = try await store.readFile(item, range: 0..<min(size, 4096))
            guard FilePreview.looksLikeText(start) else { throw Failure.notText }
            asText = true
        }

        try checkFreeSpace(for: size)

        let folder = FilePreview.rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        let fileURL = folder.appendingPathComponent(FilePreview.safeFileName(item.name, asText: asText))

        do {
            guard FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: protection) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }

            progress = size > 0 ? 0 : nil
            var offset: Int64 = 0
            while offset < size {
                try Task.checkCancellation()
                let end = min(offset + Self.chunkSize, size)
                let data = try await store.readFile(item, range: offset..<end)
                if data.isEmpty { break }
                try handle.write(contentsOf: data)
                offset += Int64(data.count)
                progress = Double(offset) / Double(size)
            }
            try Task.checkCancellation()
            return fileURL
        } catch {
            FilePreview.remove(fileURL)
            throw error
        }
    }

    private func checkFreeSpace(for size: Int64) throws {
        let values = try? FilePreview.rootDirectory.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        // Keep 200 MB spare so opening a file never fills the phone.
        if let available = values?.volumeAvailableCapacityForImportantUsage,
           size + 200 * 1024 * 1024 > available {
            throw Failure.notEnoughSpace(needed: size)
        }
    }
}
