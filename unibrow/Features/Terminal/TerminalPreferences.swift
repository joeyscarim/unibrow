import SwiftUI
import UIKit
import SwiftTerm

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

    func uiFont(size: CGFloat) -> UIFont {
        switch self {
        case .sfMono:
            UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .menlo:
            UIFont(name: "Menlo-Regular", size: size)
                ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .courier:
            UIFont(name: "CourierNewPSMT", size: size)
                ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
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
    case haptic
    case flash
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .haptic: "Vibrate"
        case .flash: "Flash"
        case .off: "Off"
        }
    }

    var bellStyle: BellStyle {
        switch self {
        case .haptic: .sound // SwiftTerm plays "sound" as a haptic on iOS.
        case .flash: .visual
        case .off: .none
        }
    }
}

/// The terminal options from Settings → Terminal, as one value the terminal applies.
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

    var font: UIFont {
        fontFamily.uiFont(size: CGFloat(fontSize))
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

/// Reads and writes the terminal options in UserDefaults. Views that use it
/// update when any option changes.
struct StoredTerminalPreferences: DynamicProperty {
    @AppStorage("terminal_font_family") var fontFamily = TerminalFontFamily.sfMono
    @AppStorage("terminal_font_size") var fontSize = TerminalPreferences.defaultFontSize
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
