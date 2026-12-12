import SwiftUI
import UIKit

/// A color theme for the whole app: the accent (buttons, links, selection) plus
/// the terminal's background, text, cursor and bar colors.
enum AppTheme: String, CaseIterable, Identifiable {
    case classic
    case midnight
    case violet
    case forest
    case ember
    case rose
    case ocean
    case mono
    case paper

    static let storageKey = "app_theme"
    static let `default` = AppTheme.classic

    var id: String { rawValue }

    var name: String {
        switch self {
        case .classic: "Classic"
        case .midnight: "Midnight"
        case .violet: "Violet"
        case .forest: "Forest"
        case .ember: "Ember"
        case .rose: "Rose"
        case .ocean: "Ocean"
        case .mono: "Mono"
        case .paper: "Paper"
        }
    }

    // MARK: Accent

    var accent: Color { Color(uiColor: accentUIColor) }

    var accentUIColor: UIColor {
        switch self {
        case .classic: .systemBlue
        case .midnight: UIColor(hex: 0x7C8CFF)
        case .violet: UIColor(hex: 0xB07CFF)
        case .forest: UIColor(hex: 0x34C77B)
        case .ember: UIColor(hex: 0xFF8A3D)
        case .rose: UIColor(hex: 0xFF5C8A)
        case .ocean: UIColor(hex: 0x22B8CF)
        case .mono: .label
        case .paper: UIColor(hex: 0xC2410C)
        }
    }

    // MARK: Terminal

    var terminalBackgroundUIColor: UIColor {
        switch self {
        case .classic: UIColor(hex: 0x000000)
        case .midnight: UIColor(hex: 0x11142A)
        case .violet: UIColor(hex: 0x170F22)
        case .forest: UIColor(hex: 0x0E1714)
        case .ember: UIColor(hex: 0x1B1311)
        case .rose: UIColor(hex: 0x1B1118)
        case .ocean: UIColor(hex: 0x0B181D)
        case .mono: UIColor(hex: 0x161616)
        case .paper: UIColor(hex: 0xFBF8F1)
        }
    }

    var terminalForegroundUIColor: UIColor {
        switch self {
        case .classic: UIColor(hex: 0xE6E6E6)
        case .midnight: UIColor(hex: 0xC9D1F5)
        case .violet: UIColor(hex: 0xE0D2F7)
        case .forest: UIColor(hex: 0xBEE3CC)
        case .ember: UIColor(hex: 0xF0D8C8)
        case .rose: UIColor(hex: 0xF3D3E0)
        case .ocean: UIColor(hex: 0xC2E8EE)
        case .mono: UIColor(hex: 0xEDEDED)
        case .paper: UIColor(hex: 0x2A2A2A)
        }
    }

    /// The terminal cursor. Mono uses the text color, since its accent is plain black/white.
    var terminalCursorUIColor: UIColor {
        self == .mono ? terminalForegroundUIColor : accentUIColor
    }

    /// Whether the terminal is dark, which decides the keyboard style and overlay colors.
    var isDarkTerminal: Bool { self != .paper }

    var terminalBackground: Color { Color(uiColor: terminalBackgroundUIColor) }
    var terminalForeground: Color { Color(uiColor: terminalForegroundUIColor) }

    /// Bars and panels around the terminal: the terminal background, nudged toward the text color.
    var terminalBarBackground: Color { Color(uiColor: terminalBarBackgroundUIColor) }

    var terminalBarBackgroundUIColor: UIColor {
        terminalBackgroundUIColor.mixed(with: terminalForegroundUIColor, amount: 0.08)
    }
}

/// Light/dark mode for the app, chosen in Settings.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "app_appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: - Environment

private struct AppThemeKey: EnvironmentKey {
    static let defaultValue = AppTheme.default
}

extension EnvironmentValues {
    var appTheme: AppTheme {
        get { self[AppThemeKey.self] }
        set { self[AppThemeKey.self] = newValue }
    }
}

// MARK: - Color helpers

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    func mixed(with other: UIColor, amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(
            red: r1 + (r2 - r1) * amount,
            green: g1 + (g2 - g1) * amount,
            blue: b1 + (b2 - b1) * amount,
            alpha: a1 + (a2 - a1) * amount
        )
    }
}
