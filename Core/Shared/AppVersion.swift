import Foundation

/// The app's version as it's shown to people, e.g. "0.5-alpha".
nonisolated enum AppVersion {
    /// The release stage shown after the version. The version itself has to be
    /// plain numbers, so the stage lives here. Empty once it's a full release.
    static let releaseStage = "alpha"

    /// The marketing version and release stage.
    static var display: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let stage = releaseStage.isEmpty ? "" : "-\(releaseStage)"
        return "\(version)\(stage)"
    }
}
