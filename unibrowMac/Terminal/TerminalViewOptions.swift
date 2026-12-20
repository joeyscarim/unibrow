import AppKit
import SwiftTerm

// The terminal options themselves are in `Core/SSH/TerminalPreferences.swift`.
// This is what the Mac's terminal view needs from them.

extension TerminalFontFamily {
    func nsFont(size: CGFloat) -> NSFont {
        fontName.flatMap { NSFont(name: $0, size: size) }
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

extension TerminalBell {
    var bellStyle: BellStyle {
        switch self {
        case .haptic: .sound // The Mac's alert sound.
        case .flash: .visual
        case .off: .none
        }
    }
}

extension TerminalPreferences {
    var font: NSFont {
        fontFamily.nsFont(size: CGFloat(fontSize))
    }

    var cursorStyle: CursorStyle {
        switch (cursorShape, cursorBlinks) {
        case (.block, true): .blinkBlock
        case (.block, false): .steadyBlock
        case (.bar, true): .blinkBar
        case (.bar, false): .steadyBar
        case (.underline, true): .blinkUnderline
        case (.underline, false): .steadyUnderline
        }
    }
}

/// The Mac's own terminal options: what the keyboard does that an iPhone's doesn't.
enum MacTerminalOptions {
    /// Whether Option is Meta (Esc before the key) on every key, rather than
    /// typing what the keyboard layout puts behind it.
    static let optionIsMetaKey = "terminal_option_is_meta"
}

/// The theme and options, shared by the terminal and the quick action window.
extension TerminalView {
    /// Applies only what changed, so an unrelated change doesn't reset the font
    /// (which clears the selection and resizes) or undo a cursor the remote app set.
    func apply(_ preferences: TerminalPreferences, previous: TerminalPreferences?) {
        if previous?.fontFamily != preferences.fontFamily || previous?.fontSize != preferences.fontSize {
            font = preferences.font
        }
        if previous?.cursorStyle != preferences.cursorStyle {
            setCursorStyle(preferences.cursorStyle)
        }
        if previous?.scrollback != preferences.scrollback {
            changeScrollback(preferences.scrollback)
        }
        bellStyle = preferences.bell.bellStyle
        copyOnSelect = preferences.copyOnSelect ? .clipboard : .off
    }

    func apply(_ theme: AppTheme) {
        nativeBackgroundColor = theme.terminalBackgroundNSColor
        nativeForegroundColor = theme.terminalForegroundNSColor
        caretColor = theme.terminalCursorNSColor
        // The theme's own red, green, blue and so on, for programs that color their output.
        installColors(theme.terminalANSIColors.map { hex in
            SwiftTerm.Color(
                red8: UInt16((hex >> 16) & 0xFF),
                green8: UInt16((hex >> 8) & 0xFF),
                blue8: UInt16(hex & 0xFF)
            )
        })
        needsDisplay = true
    }

    /// What a machine may and may not do to this Mac through its terminal.
    /// SwiftTerm already refuses to let a program read or set the clipboard
    /// and to move or resize the window; this is the rest.
    func lockDown() {
        // Only an address you can see can be clicked: a hidden one behind
        // other text (OSC 8) is never a link.
        enableOsc8Hyperlinks = false
        // A way for a program to read back what's on the screen.
        enableRectangularAreaChecksum = false
    }

    /// Shows the find bar, or goes to the next or previous match. The view
    /// takes these from a menu item, by the number on it.
    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    /// The text on the screen and above it, for the window check.
    var text: String {
        String(decoding: getBufferAsData(), as: UTF8.self)
    }

    /// Only the lines in view, for the window check.
    var screenText: String {
        visibleRowsText(0..<terminalDimensions.rows).joined(separator: "\n")
    }
}
