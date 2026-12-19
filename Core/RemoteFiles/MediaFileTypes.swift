import Foundation

/// Which files the app treats as photos and videos.
nonisolated enum MediaFileTypes {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    /// Videos VLC can play.
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv",
        "ts", "m2ts", "mts", "mpg", "mpeg", "3gp", "ogv"
    ]

    /// Videos AVFoundation can read, which is the quicker way to make their
    /// thumbnails. Other videos get theirs from VLC.
    static let avFoundationVideoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    /// Photos that often carry a small preview in their EXIF header.
    static let embeddedPreviewExtensions: Set<String> = ["jpg", "jpeg"]

    static func fileExtension(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    static func isImage(_ name: String) -> Bool {
        imageExtensions.contains(fileExtension(name))
    }

    static func isVideo(_ name: String) -> Bool {
        videoExtensions.contains(fileExtension(name))
    }
}
