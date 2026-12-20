import SwiftUI

enum TerminalFontFamily: String, CaseIterable, Identifiable {
    case sfMono
    case menlo
    case courier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sfMono: "SF Mono"
        case .menlo: "Menlo"
        case .courier: "Courier"
        }
    }

    /// The font's name, or nil for the system's own monospaced font.
    var fontName: String? {
        switch self {
        case .sfMono: nil
        case .menlo: "Menlo-Regular"
        case .courier: "CourierNewPSMT"
        }
    }
}

enum TerminalCursorShape: String, CaseIterable, Identifiable {
    case block
    case bar
    case underline

    var id: String { rawValue }

    var title: String {
        switch self {
        case .block: "Block"
        case .bar: "Bar"
        case .underline: "Underline"
        }
    }
}

enum TerminalBell: String, CaseIterable, Identifiable {
    /// A vibration on the iPhone; the Mac, which can't vibrate, plays its alert sound.
    case haptic
    case flash
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .haptic:
            #if os(iOS)
            "Vibrate"
            #else
            "Sound"
            #endif
        case .flash: "Flash"
        case .off: "Off"
        }
    }
}

/// The terminal options from Settings, as one value the terminal applies. Each
/// app adds what its terminal view needs from it: the font and the cursor
/// style in the view's own terms.
struct TerminalPreferences: Equatable {
    static let fontSizeRange = 9...24
    static let defaultFontSize = 13
    static let scrollbackOptions = [500, 1_000, 5_000, 10_000]
    static let defaultScrollback = 1_000

    var fontFamily: TerminalFontFamily
    var fontSize: Int
    var cursorShape: TerminalCursorShape
    var cursorBlinks: Bool
    var bell: TerminalBell
    var copyOnSelect: Bool
    var scrollback: Int
}

/// Reads and writes the terminal options in UserDefaults. Views that use it
/// update when any option changes.
struct StoredTerminalPreferences: DynamicProperty {
    static let fontSizeKey = "terminal_font_size"

    @AppStorage("terminal_font_family") var fontFamily = TerminalFontFamily.sfMono
    @AppStorage(StoredTerminalPreferences.fontSizeKey) var fontSize = TerminalPreferences.defaultFontSize
    @AppStorage("terminal_cursor_shape") var cursorShape = TerminalCursorShape.block
    @AppStorage("terminal_cursor_blinks") var cursorBlinks = true
    @AppStorage("terminal_bell") var bell = TerminalBell.haptic
    @AppStorage("terminal_copy_on_select") var copyOnSelect = false
    @AppStorage("terminal_scrollback") var scrollback = TerminalPreferences.defaultScrollback

    var value: TerminalPreferences {
        TerminalPreferences(
            fontFamily: fontFamily,
            fontSize: min(max(fontSize, TerminalPreferences.fontSizeRange.lowerBound),
                          TerminalPreferences.fontSizeRange.upperBound),
            cursorShape: cursorShape,
            cursorBlinks: cursorBlinks,
            bell: bell,
            copyOnSelect: copyOnSelect,
            scrollback: scrollback
        )
    }
}
