import SwiftUI
import UIKit
import SwiftTerm

/// Hosts SwiftTerm's UIKit `TerminalView` and wires it to an `SSHSession`.
/// (SwiftTerm's own SwiftUI wrapper is debug-only, so we roll our own.)
struct SSHTerminalSurface: UIViewRepresentable {
    let session: SSHSession

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> TerminalView {
        let terminalView = TerminalView(frame: .zero)
        terminalView.terminalDelegate = context.coordinator
        terminalView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        terminalView.nativeBackgroundColor = .black
        terminalView.nativeForegroundColor = UIColor(white: 0.9, alpha: 1)
        terminalView.keyboardAppearance = .dark

        session.onOutput = { [weak terminalView] bytes in
            terminalView?.feed(byteArray: bytes)
        }

        DispatchQueue.main.async {
            _ = terminalView.becomeFirstResponder()
        }

        return terminalView
    }

    func updateUIView(_ terminalView: TerminalView, context: Context) {}

    static func dismantleUIView(_ terminalView: TerminalView, coordinator: Coordinator) {
        coordinator.session.onOutput = nil
    }

    final class Coordinator: NSObject, TerminalViewDelegate {
        let session: SSHSession

        init(session: SSHSession) {
            self.session = session
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            session.send(Array(data))
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            session.resize(columns: newCols, rows: newRows)
        }

        func setTerminalTitle(source: TerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func scrolled(source: TerminalView, position: Double) {}

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
