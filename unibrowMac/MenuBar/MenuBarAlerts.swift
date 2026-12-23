import AppKit

/// The questions and messages of the menu bar's items. They're alerts of
/// their own rather than sheets: there may be no window to show one on.
@MainActor
enum MenuBarAlerts {
    /// Asks for a password, in front of whatever app is.
    static func ask(_ question: MenuBarModel.PasswordQuestion) async -> MenuBarModel.PasswordAnswer? {
        let alert = NSAlert()
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        var remember: NSButton?

        switch question {
        case .signIn(let machine, let refused):
            alert.messageText = "Password for \(machine.name)"
            let user = machine.sshConnection?.username ?? ""
            alert.informativeText = refused
                ? PasswordPrompt.refused + " Enter the SSH password for \(user) on \(machine.name)."
                : "Enter the SSH password for \(user) on \(machine.name)."
            let box = NSButton(checkboxWithTitle: "Remember in Keychain", target: nil, action: nil)
            box.state = .on
            remember = box
        case .sudo(let machine, let title, let wrongBefore):
            alert.messageText = "“\(title)” needs a password"
            let user = machine.sshConnection?.username ?? ""
            alert.informativeText = (wrongBefore ? "That password wasn't right. " : "")
                + "sudo on \(machine.name) is asking for the password of \(user). It's typed in for this run only, and not saved."
        }
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let stack = NSStackView(views: [field] + (remember.map { [$0] } ?? []))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: remember == nil ? 22 : 52)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field

        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return MenuBarModel.PasswordAnswer(password: field.stringValue, remember: remember?.state == .on)
    }

    /// Says an item didn't work: why, and the end of what it printed.
    static func showFailure(title: String, problem: String?, output: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(title)” didn't work"
        let printed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if let problem { parts.append(problem) }
        if !printed.isEmpty {
            let shown = printed.count > 1_500 ? "…" + printed.suffix(1_500) : printed
            parts.append("It printed:\n\(shown)")
        }
        alert.informativeText = parts.isEmpty ? "It ended without saying why." : parts.joined(separator: "\n\n")
        alert.addButton(withTitle: "OK")
        if !printed.isEmpty { alert.addButton(withTitle: "Copy Output") }
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(output, forType: .string)
        }
    }
}
