import Foundation

nonisolated enum ProtectedFileStorage {
    static let fileProtection: FileProtectionType = .completeUnlessOpen
    static let thumbnailCacheProtection: FileProtectionType = .complete
    static let tempVideoDirectoryName = "SMBTempVideos"
    static let thumbnailCacheDirectoryName = "ThumbnailCache"
    /// Where thumbnails were cached before their file names were hashed. Those
    /// names were the file's path in base64, and early builds wrote plain JPEGs.
    static let legacyThumbnailCacheDirectoryName = "SMBThumbnailCache"

    static func applyProtection(at url: URL) throws {
        try FileManager.default.setAttributes(
            [.protectionKey: fileProtection],
            ofItemAtPath: url.path
        )
    }

    static func ensureDirectory(at url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try applyProtection(at: url)
    }

    static func writeProtectedData(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try applyProtection(at: url)
    }

    static func ensureThumbnailCacheDirectory(at url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        try FileManager.default.setAttributes(
            [.protectionKey: thumbnailCacheProtection],
            ofItemAtPath: url.path
        )
    }

    static func writeEncryptedThumbnail(_ jpegData: Data, to url: URL) throws {
        let encrypted = try ThumbnailCacheEncryption.encrypt(jpegData)
        try encrypted.write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.protectionKey: thumbnailCacheProtection],
            ofItemAtPath: url.path
        )
    }

    static func readEncryptedThumbnail(from url: URL) throws -> Data {
        let encrypted = try Data(contentsOf: url)
        return try ThumbnailCacheEncryption.decrypt(encrypted)
    }

    static var tempVideoDirectory: URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(tempVideoDirectoryName, isDirectory: true)
        try? ensureDirectory(at: url)
        return url
    }

    static var thumbnailCacheDirectory: URL {
        let url = URL.cachesDirectory
            .appendingPathComponent(thumbnailCacheDirectoryName, isDirectory: true)
        try? ensureThumbnailCacheDirectory(at: url)
        return url
    }

    static func makeTempVideoURL(fileExtension: String) -> URL {
        tempVideoDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(fileExtension.isEmpty ? "mp4" : fileExtension)
    }

    /// Deletes the old thumbnail cache folder, whose file names showed which
    /// files had thumbnails. Runs in the background; does nothing once it's gone.
    static func removeLegacyThumbnailCache() {
        let directory = URL.cachesDirectory
            .appendingPathComponent(legacyThumbnailCacheDirectoryName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Removes leftover partial/full video files from prior sessions or crashes.
    static func sweepStaleTempVideos() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(tempVideoDirectoryName, isDirectory: true)

        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
