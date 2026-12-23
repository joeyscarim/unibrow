import AppKit
import SwiftTerm
import SwiftUI

/// What a terminal view is wired to: a shell on a machine (`SSHSession`), or
/// a quick action's output (`QuickActionRun`).
@MainActor
protocol TerminalEnd: AnyObject {
    /// Receives what to show. Whatever arrived before it was set comes first.
    var onOutput: ((ArraySlice<UInt8>) -> Void)? { get set }
    func send(_ bytes: [UInt8])
    func resize(columns: Int, rows: Int)
}

extension SSHSession: TerminalEnd {}
extension QuickActionRun: TerminalEnd {}

/// Hosts SwiftTerm's AppKit `TerminalView` and wires it to a `TerminalEnd`.
struct TerminalSurface: NSViewRepresentable {
    let end: any TerminalEnd
    let theme: AppTheme
    let preferences: TerminalPreferences
    var optionIsMeta = false
    /// Shows output only: it can be selected and copied, but nothing typed,
    /// pasted or clicked reaches the machine.
    var isReadOnly = false
    /// A view made before, for a terminal shown again: it keeps what was on
    /// its screen, and the shell's output while it was away comes after.
    var reusing: TerminalView?
    /// Handed the view once it's made, for the menu commands that act on it.
    var onMake: ((TerminalView) -> Void)?
    /// Called when a program names the window.
    var onTitle: ((String) -> Void)?
    /// A shell's view takes the keyboard when it lands in a window. A pane
    /// under the files only does when it's asked for, not each time the
    /// window comes back to its machine.
    var takesKeyboard = true
    /// Told when a shell's view gets the keyboard and when it loses it.
    var onFocus: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> TerminalView {
        let view: TerminalView = reusing ?? (isReadOnly ? OutputTerminalView(frame: .zero) : ShellTerminalView(frame: .zero))
        view.terminalDelegate = context.coordinator
        view.lockDown()
        view.apply(theme)
        view.apply(preferences, previous: nil)
        context.coordinator.appliedTheme = theme
        context.coordinator.appliedPreferences = preferences
        apply(optionIsMeta, to: view)
        if isReadOnly {
            // Clicks select text; they're never passed to the program.
            view.allowMouseReporting = false
            context.coordinator.ignoreTyping(in: view)
        }
        context.coordinator.onTitle = onTitle
        context.coordinator.attach(view, to: end)
        if let shell = view as? ShellTerminalView {
            shell.takesKeyboardOnArrival = takesKeyboard
            shell.onFocus = onFocus
        }
        onMake?(view)
        return view
    }

    func updateNSView(_ view: TerminalView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onTitle = onTitle
        if coordinator.end !== end {
            coordinator.attach(view, to: end)
        }
        if coordinator.appliedPreferences != preferences {
            view.apply(preferences, previous: coordinator.appliedPreferences)
            coordinator.appliedPreferences = preferences
        }
        if coordinator.appliedTheme != theme {
            view.apply(theme)
            coordinator.appliedTheme = theme
        }
        apply(optionIsMeta, to: view)
        if let shell = view as? ShellTerminalView {
            shell.takesKeyboardOnArrival = takesKeyboard
            shell.onFocus = onFocus
        }
    }

    static func dismantleNSView(_ view: TerminalView, coordinator: Coordinator) {
        coordinator.detach()
        coordinator.stopIgnoringTyping()
    }

    /// With Option as Meta off, Option types what the keyboard layout puts
    /// behind each key ("@" or "|" on many layouts), but still moves by a
    /// word with the arrows and deletes one with Delete.
    private func apply(_ optionIsMeta: Bool, to view: TerminalView) {
        if view.optionAsMetaKey != optionIsMeta { view.optionAsMetaKey = optionIsMeta }
        if !view.optionAsMetaKeyForFunctionalKeys { view.optionAsMetaKeyForFunctionalKeys = true }
    }

    final class Coordinator: NSObject, TerminalViewDelegate {
        private(set) var end: (any TerminalEnd)?
        /// Which coordinator each end's output goes to. A shell moved to
        /// another window (a pane taken out to a tab) has a new one there, and
        /// the old one letting go mustn't cut it off.
        private static var owners: [ObjectIdentifier: ObjectIdentifier] = [:]
        var appliedTheme: AppTheme?
        var appliedPreferences: TerminalPreferences?
        var onTitle: ((String) -> Void)?

        private var pendingResize: DispatchWorkItem?
        private var keyMonitor: Any?
        private var reportedSize = false
        /// The size last heard from the view, for an end attached later.
        private var size: (columns: Int, rows: Int)?

        /// Wires the view to `end`, letting go of the one before it.
        func attach(_ view: TerminalView, to end: any TerminalEnd) {
            detach()
            self.end = end
            Self.owners[ObjectIdentifier(end)] = ObjectIdentifier(self)
            reportedSize = false
            if let size {
                reportedSize = true
                end.resize(columns: size.columns, rows: size.rows)
            }
            end.onOutput = { [weak view] bytes in
                view?.feed(byteArray: bytes)
            }
        }

        func detach() {
            pendingResize?.cancel()
            pendingResize = nil
            if let end, Self.owners[ObjectIdentifier(end)] == ObjectIdentifier(self) {
                Self.owners[ObjectIdentifier(end)] = nil
                end.onOutput = nil
            }
            end = nil
        }

        /// Keeps what's typed while `view` has the keyboard from reaching it,
        /// for a view that only shows output. ⌘ shortcuts still get through,
        /// so Copy and Select All work.
        func ignoreTyping(in view: TerminalView) {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
                guard let view, event.window === view.window, view.window?.firstResponder === view,
                      !event.modifierFlags.contains(.command) else { return event }
                return nil
            }
        }

        func stopIgnoringTyping() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            end?.send(Array(data))
        }

        /// Tell the server about the new size once it settles, so dragging
        /// the window's edge becomes one resize rather than dozens (each one
        /// makes the shell redraw its prompt).
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            size = (newCols, newRows)
            pendingResize?.cancel()
            // The first size goes straight through: the shell waits for it.
            if !reportedSize {
                reportedSize = true
                end?.resize(columns: newCols, rows: newRows)
                return
            }
            let work = DispatchWorkItem { [weak self] in
                self?.end?.resize(columns: newCols, rows: newRows)
            }
            pendingResize = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }

        func setTerminalTitle(source: TerminalView, title: String) {
            onTitle?(title)
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func scrolled(source: TerminalView, position: Double) {}

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

        /// A ⌘-click on a link. Only a web address that's there to be read
        /// opens; anything else a machine prints (a file on this Mac, another
        /// app's link) is left alone.
        func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
            guard !request.isExplicit, let address = TerminalLinks.webAddress(request.link) else { return }
            NSWorkspace.shared.open(address)
        }
    }
}

/// Which of the links a machine prints may be opened.
nonisolated enum TerminalLinks {
    /// The link as a web address, or nil if it's anything else.
    static func webAddress(_ link: String) -> URL? {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        return parts.url
    }
}

/// The terminal of a shell: takes the keyboard as soon as it's in a window,
/// unless told not to, and says when it has it.
final class ShellTerminalView: TerminalView {
    var takesKeyboardOnArrival = true
    var onFocus: ((Bool) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            // Taken out of the window, which doesn't always say it resigned.
            report(false)
            return
        }
        guard takesKeyboardOnArrival else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder !== self else { return }
            window.makeFirstResponder(self)
        }
    }

    /// Set when it becomes first responder and when it stops.
    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            report(newValue)
        }
    }

    /// Later, since it can happen while SwiftUI is updating the window.
    private func report(_ focused: Bool) {
        guard let onFocus else { return }
        DispatchQueue.main.async { onFocus(focused) }
    }

    /// The pointer turns to a hand only over what a click would open.
    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        !isExplicit && TerminalLinks.webAddress(link) != nil
    }
}

/// The terminal a quick action's output is shown in. It can have the
/// keyboard, so that Copy and Select All work, but passes nothing on: keys
/// are stopped before they get here (`Coordinator.ignoreTyping`), and text
/// from anywhere else (an input method, the emoji picker, dictation, Paste)
/// is dropped.
final class OutputTerminalView: TerminalView {
    override func insertText(_ string: Any, replacementRange: NSRange) {}

    override func paste(_ sender: Any) {}

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        !isExplicit && TerminalLinks.webAddress(link) != nil
    }
}
