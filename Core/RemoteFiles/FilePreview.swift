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
        "html", "htm", "xhtml", "xht", "xhtm", "shtml", "svg", "svgz",
    ]

    /// XHTML is its own type, not a kind of HTML, so it's checked by name.
    private static let xhtml = UTType("public.xhtml")

    /// Link files and saved pages that aren't a type the system knows.
    private static let linkExtensions: Set<String> = [
        "webarchive", "webloc", "inetloc", "url", "mht", "mhtml",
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
        if let xhtml, type.conforms(to: xhtml) {
            return .text
        }
        if type.conforms(to: .text) {
            return .native
        }
        // A known type that isn't text (a zip, a disk image…).
        return nil
    }

    /// Whether Quick Look could open `name` as a web page even though it isn't
    /// one of the kinds above: a saved page, or a link file, which it may show
    /// by loading the page the link points at.
    ///
    /// The iPhone never previews these. The Mac hands Quick Look every file,
    /// so it asks this first and shows them as text instead.
    static func opensAsWebPage(_ name: String) -> Bool {
        let ext = MediaFileTypes.fileExtension(name)
        if linkExtensions.contains(ext) { return true }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .webArchive) || type.conforms(to: .internetLocation)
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
