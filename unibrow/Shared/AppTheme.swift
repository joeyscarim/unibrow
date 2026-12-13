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

    /// The 16 colors programs ask for by name, in ANSI order: black, red, green,
    /// yellow, blue, magenta, cyan, white, then the bright version of each.
    /// Tinted toward each theme. Dark themes get light colors; Paper gets darker
    /// ones that read on its light background. Bright black is what shells use
    /// for dim text like suggestions, so it stays readable but quiet.
    var terminalANSIColors: [UInt32] {
        switch self {
        case .classic: [
            0x2B2B2B, 0xFF5F57, 0x32D74B, 0xFFD60A, 0x409CFF, 0xBF5AF2, 0x64D2FF, 0xC7C7C7,
            0x767676, 0xFF8A84, 0x6BE87F, 0xFFE45C, 0x7AB8FF, 0xD68CF7, 0x99E2FF, 0xFFFFFF,
        ]
        case .midnight: [
            0x252A48, 0xF2708A, 0x7FD99A, 0xF0CC7A, 0x7C8CFF, 0xC08CFF, 0x6FD3E8, 0xB4BCE0,
            0x5F6894, 0xFF95A8, 0xA3EDB6, 0xFFE0A0, 0xA3AEFF, 0xD6B0FF, 0x9CE5F3, 0xEEF1FF,
        ]
        case .violet: [
            0x2C2140, 0xFF6F91, 0x86E0A8, 0xF5D07A, 0x8FA2FF, 0xB07CFF, 0x7DD6E3, 0xCDBFE6,
            0x6E5C8C, 0xFF9AB2, 0xABEFC4, 0xFFE2A3, 0xB3C0FF, 0xCEA6FF, 0xA6E8F0, 0xF6F0FF,
        ]
        case .forest: [
            0x1F2E28, 0xE8756B, 0x34C77B, 0xD9C26A, 0x6FA8DC, 0xC68AD8, 0x5CC8B5, 0xA9CDB7,
            0x587568, 0xF59D94, 0x6FE0A2, 0xEAD892, 0x98C4EC, 0xDBADE8, 0x8BDFD0, 0xE8F7EE,
        ]
        case .ember: [
            0x2F221E, 0xF2604E, 0xA6C76A, 0xF5B84A, 0x7FA6D6, 0xD68AB0, 0x7CC0B2, 0xDCC4B4,
            0x7E6458, 0xFF8B7A, 0xC3DE8E, 0xFFD27A, 0xA6C3E6, 0xEBAACB, 0xA3D8CC, 0xFFF1E6,
        ]
        case .rose: [
            0x30202B, 0xFF5C8A, 0x8FD6A0, 0xF2C97A, 0x8DA8F0, 0xD98AE0, 0x7FD0D8, 0xDEC0CD,
            0x7E5C6E, 0xFF8FB0, 0xB2E8BE, 0xFFE0A3, 0xB0C3F7, 0xEBB0F0, 0xA8E3E8, 0xFFF0F5,
        ]
        case .ocean: [
            0x1A2D34, 0xEF6F6C, 0x7ED6A0, 0xE8C872, 0x5AA8E8, 0xC38AE0, 0x22B8CF, 0xABD3DA,
            0x52767F, 0xFF9896, 0xA3E8BD, 0xF7DE9A, 0x88C4F2, 0xD8ADEE, 0x6FD8E8, 0xEAF9FC,
        ]
        case .mono: [
            0x2A2A2A, 0xC98A8A, 0x9DBF9D, 0xCFC18F, 0x92A8C9, 0xB79AC4, 0x94C2C2, 0xCFCFCF,
            0x777777, 0xE0AAAA, 0xBAD8BA, 0xE3D8AE, 0xB2C4DE, 0xD0B8DA, 0xB3D9D9, 0xFFFFFF,
        ]
        case .paper: [
            0x2A2A2A, 0xB42318, 0x2F7D32, 0x8A6100, 0x1F5FAD, 0x8E3A9D, 0x117A83, 0x6E685D,
            0x8A8478, 0xC4291B, 0x1F7A44, 0x8F6400, 0x1D63C2, 0x9B3DAE, 0x0F7A84, 0x4D483F,
        ]
        }
    }

    /// One of `terminalANSIColors` (0–15), e.g. 4 for blue.
    func terminalANSIColor(_ index: Int) -> Color {
        Color(uiColor: UIColor(hex: terminalANSIColors[index]))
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
