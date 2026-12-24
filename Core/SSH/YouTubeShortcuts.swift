import Foundation

/// One of YouTube's keyboard shortcuts (or the browser's, for going back), as
/// the key to press on the Mac. They work in the browser with a YouTube
/// video's page in front.
nonisolated struct YouTubeShortcut: Identifiable, Equatable {
    let title: String
    let systemImage: String
    /// The key as YouTube's help shows it, e.g. "K", "⇧N" or "⌘[".
    let keyLabel: String
    let command: RemoteMacScript.Command

    var id: String { title }

    /// A key that types `character` (shift added when it needs it), held
    /// with `modifiers`.
    private init(_ title: String, _ systemImage: String, _ character: Character, modifiers: MacModifiers = []) {
        let (code, shift) = MacKeyCode.key(for: character) ?? (0, false)
        self.title = title
        self.systemImage = systemImage
        // In the Mac's order: ⌃ ⌥ ⇧ ⌘.
        self.keyLabel = (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (shift && character.isLetter ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "")
            + String(character).uppercased()
        self.command = .key(code: code, modifiers: shift ? modifiers.union(.shift) : modifiers, text: String(character))
    }

    /// A key that types nothing (the arrows).
    private init(_ title: String, _ systemImage: String, keyLabel: String, code: Int) {
        self.title = title
        self.systemImage = systemImage
        self.keyLabel = keyLabel
        self.command = .key(code: code, modifiers: [], text: nil)
    }
}

extension YouTubeShortcut {
    static let playPause = YouTubeShortcut("Play or Pause", "playpause.fill", "k")
    static let back10 = YouTubeShortcut("Back 10 Seconds", "gobackward.10", "j")
    static let forward10 = YouTubeShortcut("Forward 10 Seconds", "goforward.10", "l")
    static let volumeUp = YouTubeShortcut("Volume Up", "speaker.plus.fill", keyLabel: "↑", code: MacKeyCode.up)
    static let volumeDown = YouTubeShortcut("Volume Down", "speaker.minus.fill", keyLabel: "↓", code: MacKeyCode.down)
    static let mute = YouTubeShortcut("Mute", "speaker.slash.fill", "m")
    static let fullScreen = YouTubeShortcut("Full Screen", "arrow.up.left.and.arrow.down.right", "f")
    /// The browser's zoom (⌘= and ⌘−, as Chrome and Safari have them).
    static let zoomIn = YouTubeShortcut("Zoom In", "plus.magnifyingglass", "=", modifiers: .command)
    static let zoomOut = YouTubeShortcut("Zoom Out", "minus.magnifyingglass", "-", modifiers: .command)
    /// The browser's own full screen (Chrome's ⌃⌘F), its window rather than the video.
    static let browserFullScreen = YouTubeShortcut("Browser Full Screen", "macwindow", "f", modifiers: [.control, .command])
    /// The browser's Back (Chrome's and Safari's ⌘[).
    static let back = YouTubeShortcut("Back", "arrow.uturn.backward", "[", modifiers: .command)
    static let search = YouTubeShortcut("Search", "magnifyingglass", "/")

    /// Every one on the controls.
    static var all: [YouTubeShortcut] {
        [
            playPause, back10, forward10, volumeUp, volumeDown,
            mute, fullScreen, browserFullScreen, zoomIn, zoomOut, back, search,
        ] + jumps
    }

    /// Jumps to the start and a few points along the video (YouTube's 0 to 9
    /// keys go to that tenth of it).
    static let jumps: [YouTubeShortcut] = [0, 2, 4, 6, 8].map { tenth in
        let digit = Character(String(tenth))
        return YouTubeShortcut(tenth == 0 ? "Jump to Start" : "Jump to \(tenth * 10)%", "", digit)
    }

    /// For a jump: how far along it goes, in percent.
    var jumpPercent: Int? {
        Int(keyLabel).map { $0 * 10 }
    }
}
