import SwiftUI
import UIKit
import SwiftTerm

// The terminal options themselves are in `Core/SSH/TerminalPreferences.swift`.
// This is what the iPhone's terminal view needs from them.

extension TerminalFontFamily {
    func uiFont(size: CGFloat) -> UIFont {
        fontName.flatMap { UIFont(name: $0, size: size) }
            ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

extension TerminalBell {
    var bellStyle: BellStyle {
        switch self {
        case .haptic: .sound // SwiftTerm plays "sound" as a haptic on iOS.
        case .flash: .visual
        case .off: .none
        }
    }
}

extension TerminalPreferences {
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
