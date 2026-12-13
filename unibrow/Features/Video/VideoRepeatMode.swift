import Foundation

/// What happens when a video ends, for both players. Folder only applies with
/// Autoplay Next Video on, since it loops the videos autoplay goes through.
enum VideoRepeatMode: String, CaseIterable, Identifiable {
    case off
    /// Plays the same video again.
    case video
    /// After the folder's last video, starts again from the first.
    case folder

    static let storageKey = "video_repeat_mode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .video: "Video"
        case .folder: "Folder"
        }
    }

    /// The choices the setting offers: Folder only while autoplay is on.
    static func options(autoplayNext: Bool) -> [VideoRepeatMode] {
        autoplayNext ? allCases : [.off, .video]
    }

    /// The mode that actually applies: a stored Folder without autoplay (say,
    /// from a restored backup) counts as Off.
    static func effective(rawValue: String, autoplayNext: Bool) -> VideoRepeatMode {
        let mode = VideoRepeatMode(rawValue: rawValue) ?? .off
        return mode == .folder && !autoplayNext ? .off : mode
    }
}
