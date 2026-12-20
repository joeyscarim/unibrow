import AppKit
import SwiftUI

/// The theme's colors as the Mac draws them. The theme itself, with its
/// colors as plain numbers, is in `Core/Shared/AppTheme.swift`. On the Mac a
/// theme colors the terminal and nothing else: the rest of the app keeps the
/// accent color chosen in System Settings.
extension AppTheme {
    /// The key Settings → Terminal keeps the chosen theme under.
    static let terminalStorageKey = "terminal_theme"

    /// The theme for one machine's terminal: its own, if it has one, or else
    /// the one chosen in Settings.
    static func terminal(for machine: Machine?, chosen: String) -> AppTheme {
        machine?.ssh?.terminalTheme.flatMap(AppTheme.init(rawValue:))
            ?? AppTheme(rawValue: chosen)
            ?? .default
    }

    var accentNSColor: NSColor {
        if let accentHex { return NSColor(hex: accentHex) }
        return self == .mono ? .labelColor : .systemBlue
    }

    var terminalBackgroundNSColor: NSColor { NSColor(hex: terminalBackgroundHex) }

    var terminalForegroundNSColor: NSColor { NSColor(hex: terminalForegroundHex) }

    /// The terminal cursor. Mono uses the text color, since its accent is plain black/white.
    var terminalCursorNSColor: NSColor {
        self == .mono ? terminalForegroundNSColor : accentNSColor
    }

    /// Bars around the terminal: the terminal background, nudged toward the text color.
    var terminalBarBackgroundNSColor: NSColor {
        terminalBackgroundNSColor.blended(withFraction: AppTheme.terminalBarMix, of: terminalForegroundNSColor)
            ?? terminalBackgroundNSColor
    }

    var terminalBackground: Color { Color(nsColor: terminalBackgroundNSColor) }
    var terminalForeground: Color { Color(nsColor: terminalForegroundNSColor) }
    var terminalBarBackground: Color { Color(nsColor: terminalBarBackgroundNSColor) }
    var terminalCursor: Color { Color(nsColor: terminalCursorNSColor) }

    /// One of `terminalANSIColors` (0–15), e.g. 4 for blue.
    func terminalANSIColor(_ index: Int) -> Color {
        Color(nsColor: NSColor(hex: terminalANSIColors[index]))
    }

    /// Light or dark, to match the terminal, for whatever is drawn over it.
    var terminalColorScheme: ColorScheme {
        isDarkTerminal ? .dark : .light
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
