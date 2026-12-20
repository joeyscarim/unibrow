import SwiftUI
import UIKit

/// The theme's colors as the iPhone draws them. The theme itself, with its
/// colors as plain numbers, is in `Core/Shared/AppTheme.swift`.
extension AppTheme {
    // MARK: Accent

    var accent: Color { Color(uiColor: accentUIColor) }

    var accentUIColor: UIColor {
        if let accentHex { return UIColor(hex: accentHex) }
        return self == .mono ? .label : .systemBlue
    }

    // MARK: Terminal

    var terminalBackgroundUIColor: UIColor { UIColor(hex: terminalBackgroundHex) }

    var terminalForegroundUIColor: UIColor { UIColor(hex: terminalForegroundHex) }

    /// One of `terminalANSIColors` (0–15), e.g. 4 for blue.
    func terminalANSIColor(_ index: Int) -> Color {
        Color(uiColor: UIColor(hex: terminalANSIColors[index]))
    }

    /// The terminal cursor. Mono uses the text color, since its accent is plain black/white.
    var terminalCursorUIColor: UIColor {
        self == .mono ? terminalForegroundUIColor : accentUIColor
    }

    var terminalBackground: Color { Color(uiColor: terminalBackgroundUIColor) }
    var terminalForeground: Color { Color(uiColor: terminalForegroundUIColor) }

    /// Bars and panels around the terminal: the terminal background, nudged toward the text color.
    var terminalBarBackground: Color { Color(uiColor: terminalBarBackgroundUIColor) }

    var terminalBarBackgroundUIColor: UIColor {
        terminalBackgroundUIColor.mixed(with: terminalForegroundUIColor, amount: AppTheme.terminalBarMix)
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
