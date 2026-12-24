import Foundation

/// One of YouTube's keyboard shortcuts (or the browser's, for going back,
/// zooming and full screen), as the key to press on the computer. They work in
/// the browser with a YouTube video's page in front.
nonisolated struct YouTubeShortcut: Identifiable, Equatable {
    typealias Command = RemoteComputerScript.Command

    let title: String
    let systemImage: String
    /// The key on a Mac, as YouTube's help shows it, e.g. "K", "⇧N" or "⌘[".
    let keyLabel: String
    private let macCommand: Command
    /// The same on Linux. YouTube's own keys are, but the browser's differ.
    private let linuxCommand: Command

    var id: String { title }

    func command(on system: RemoteSystem) -> Command {
        switch system {
        case .mac: macCommand
        case .linux: linuxCommand
        }
    }

    /// A key that types `character` (shift added when it needs it), held
    /// with `modifiers`; on Linux, `linux` if it's different there.
    private init(
        _ title: String, _ systemImage: String, _ character: Character,
        modifiers: MacModifiers = [], linux: Command? = nil
    ) {
        let shift = MacKeyCode.key(for: character)?.shift ?? false
        self.title = title
        self.systemImage = systemImage
        // In the Mac's order: ⌃ ⌥ ⇧ ⌘.
        self.keyLabel = (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (shift && character.isLetter ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "")
            + String(character).uppercased()
        self.macCommand = Self.key(character, modifiers)
        self.linuxCommand = linux ?? macCommand
    }

    /// A key that types nothing (the arrows).
    private init(_ title: String, _ systemImage: String, keyLabel: String, code: Int) {
        self.title = title
        self.systemImage = systemImage
        self.keyLabel = keyLabel
        self.macCommand = .key(code: code, modifiers: [], text: nil)
        self.linuxCommand = macCommand
    }

    private static func key(_ character: Character, _ modifiers: MacModifiers = []) -> Command {
        let (code, shift) = MacKeyCode.key(for: character) ?? (0, false)
        return .key(code: code, modifiers: shift ? modifiers.union(.shift) : modifiers, text: String(character))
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
    /// The browser's zoom (⌘= and ⌘−, as Chrome and Safari have them; Ctrl on Linux).
    static let zoomIn = YouTubeShortcut(
        "Zoom In", "plus.magnifyingglass", "=", modifiers: .command, linux: key("=", .control)
    )
    static let zoomOut = YouTubeShortcut(
        "Zoom Out", "minus.magnifyingglass", "-", modifiers: .command, linux: key("-", .control)
    )
    /// The browser's own full screen (Chrome's ⌃⌘F, F11 on Linux), its window
    /// rather than the video.
    static let browserFullScreen = YouTubeShortcut(
        "Browser Full Screen", "macwindow", "f", modifiers: [.control, .command],
        linux: .key(code: MacKeyCode.f11, modifiers: [], text: nil)
    )
    /// The browser's Back (Chrome's and Safari's ⌘[, Alt+Left on Linux).
    static let back = YouTubeShortcut(
        "Back", "arrow.uturn.backward", "[", modifiers: .command,
        linux: .key(code: MacKeyCode.left, modifiers: .option, text: nil)
    )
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
