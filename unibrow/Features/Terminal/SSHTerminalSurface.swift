import SwiftUI
import UIKit
import SwiftTerm

/// Hosts SwiftTerm's UIKit `TerminalView` and wires it to an `SSHSession`.
/// (SwiftTerm's own SwiftUI wrapper is debug-only, so we roll our own.)
struct SSHTerminalSurface: UIViewRepresentable {
    let session: SSHSession
    let keyboard: TerminalKeyboardController
    let theme: AppTheme

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> TerminalView {
        let terminalView = keyboard.makeTerminalView()
        terminalView.terminalDelegate = context.coordinator
        terminalView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        // UIViews default to stretching their last drawing to fit a new size until
        // they redraw, which made the text visibly stretch as the keyboard opened or
        // closed. Pin it to the top-left so a resize never scales the text.
        terminalView.contentMode = .topLeft
        apply(theme, to: terminalView)
        context.coordinator.appliedTheme = theme

        session.onOutput = { [weak terminalView] bytes in
            terminalView?.feed(byteArray: bytes)
        }

        DispatchQueue.main.async {
            _ = terminalView.becomeFirstResponder()
        }

        return terminalView
    }

    func updateUIView(_ terminalView: TerminalView, context: Context) {
        guard context.coordinator.appliedTheme != theme else { return }
        context.coordinator.appliedTheme = theme
        apply(theme, to: terminalView)
    }

    private func apply(_ theme: AppTheme, to terminalView: TerminalView) {
        terminalView.nativeBackgroundColor = theme.terminalBackgroundUIColor
        terminalView.nativeForegroundColor = theme.terminalForegroundUIColor
        terminalView.backgroundColor = theme.terminalBackgroundUIColor
        terminalView.layer.backgroundColor = theme.terminalBackgroundUIColor.cgColor
        terminalView.caretColor = theme.terminalCursorUIColor
        // SwiftTerm leaves empty cells transparent so the layer color shows through,
        // but the layer ends up marked opaque, which turns those cells black. Undo that.
        terminalView.isOpaque = false
        terminalView.layer.isOpaque = false
        if let keyBar = terminalView.inputAccessoryView as? TerminalKeyBar {
            keyBar.accentColor = theme.accentUIColor
            keyBar.barColor = theme.terminalBarBackgroundUIColor
            keyBar.keyColor = theme.terminalForegroundUIColor
        }

        let keyboardAppearance: UIKeyboardAppearance = theme.isDarkTerminal ? .dark : .light
        if terminalView.keyboardAppearance != keyboardAppearance {
            terminalView.keyboardAppearance = keyboardAppearance
            if terminalView.isFirstResponder {
                terminalView.reloadInputViews()
            }
        }
        terminalView.setNeedsDisplay()
    }

    static func dismantleUIView(_ terminalView: TerminalView, coordinator: Coordinator) {
        coordinator.session.onOutput = nil
    }

    final class Coordinator: NSObject, TerminalViewDelegate {
        let session: SSHSession
        var appliedTheme: AppTheme?

        init(session: SSHSession) {
            self.session = session
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            session.send(Array(data))
        }

        private var pendingResize: DispatchWorkItem?

        /// Tell the server about the new size once it settles, so a burst of layout
        /// changes becomes one resize (each one makes the shell redraw its prompt).
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            pendingResize?.cancel()
            let session = session
            let work = DispatchWorkItem {
                session.resize(columns: newCols, rows: newRows)
            }
            pendingResize = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }

        func setTerminalTitle(source: TerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func scrolled(source: TerminalView, position: Double) {}

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
