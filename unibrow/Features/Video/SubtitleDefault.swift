import Foundation

/// Whether videos start with subtitles on. You can still change it per video
/// from the player's subtitle menu.
enum SubtitleDefault: String, CaseIterable, Identifiable {
    /// Use whichever track the file marks as default, like VLC does.
    case automatic
    case off

    static let storageKey = "video_subtitle_default"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .off: "Off"
        }
    }

    static var current: SubtitleDefault {
        UserDefaults.standard.string(forKey: storageKey).flatMap(SubtitleDefault.init) ?? .automatic
    }
}
