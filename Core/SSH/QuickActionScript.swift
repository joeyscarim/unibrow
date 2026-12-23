import Foundation

/// How a quick action runs in a shell: the line typed at its prompt, and
/// sorting out what the shell prints into the command's output and the rest.
///
/// The typed line prints a start marker, runs the command, prints an end marker
/// with its exit code, then replaces the shell with a fresh login shell. That
/// fresh shell is where Open in Terminal carries on (in the folder the command
/// left it in), and replacing the shell keeps the typed line out of its
/// history. The markers are typed split in two, so the shell's echo of the line
/// never matches them; only `printf` running prints them whole.
nonisolated struct QuickActionScript {
    let id: String

    init(id: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")) {
        self.id = id
    }

    var startMarker: [UInt8] { Array("UNIBROW_\(id)S".utf8) }
    var endMarker: [UInt8] { Array("UNIBROW_\(id)E:".utf8) }
    /// What `sudo` prints in place of its password prompt, when the line
    /// asks it to (see `typedLine(for:answeringPasswords:)`).
    var passwordMarker: [UInt8] { Array("UNIBROW_\(id)P:".utf8) }

    /// The line typed at the prompt. It starts with a space, which keeps it out
    /// of the history of shells set to skip such lines (and fish's always). The
    /// command goes in base64 and everything else avoids `'` and `\\`, so the
    /// line reads the same to fish and to sh, bash and zsh: each runs only the
    /// part written for it. Pagers are turned off for the command, since nobody
    /// can scroll one in the sheet.
    ///
    /// With `answeringPasswords`, `sudo` prints `passwordMarker` instead of
    /// its usual prompt (through `SUDO_PROMPT`, which it reads), so whoever
    /// runs the line can tell when it's waiting for a password and type one.
    /// Like the other markers it's put together by `printf`, so the echo of
    /// the line never holds it whole.
    func typedLine(for command: String, answeringPasswords: Bool = false) -> String {
        let normalized = command.replacingOccurrences(of: "\r\n", with: "\n")
        let encoded = Data(normalized.utf8).base64EncodedString()
        let start = "printf \"%s%s\\n\" UNIBROW_ \(id)S"
        let end = "printf \"%s%s:%s\\n\" UNIBROW_ \(id)E"
        let prompt = "printf \"%s%s:\" UNIBROW_ \(id)P"
        // Without a history file, the shell can't save this line: bash saves its
        // history when it's replaced, and both do when the command runs `exit`.
        // The fresh shell sets it again.
        // Exported, not put in front of `eval`: zsh and dash don't hand
        // that on to what `eval` runs. Unset again before the fresh shell.
        let posixPrompt = answeringPasswords ? "export SUDO_PROMPT=\"$(\(prompt))\"; " : ""
        let posixUnset = answeringPasswords ? "unset SUDO_PROMPT; " : ""
        let fishPrompt = answeringPasswords ? "set -lx SUDO_PROMPT (\(prompt)); " : ""
        let posix = "unset HISTFILE; \(start); \(posixPrompt)PAGER=cat GIT_PAGER=cat MANPAGER=cat SYSTEMD_PAGER=cat "
            + "eval \"$(printf %s \(encoded) | base64 -d)\"; \(end) \"$?\"; \(posixUnset)exec $SHELL -l"
        let fish = "begin; set -lx PAGER cat; set -lx GIT_PAGER cat; set -lx MANPAGER cat; set -lx SYSTEMD_PAGER cat; "
            + fishPrompt
            + "\(start); eval (printf %s \(encoded) | base64 -d | string collect); end; \(end) $status; exec $SHELL -l"
        return " test -n \"$FISH_VERSION\" && eval '\(fish)'; eval '\(posix)'\r"
    }

    /// The command as it would look typed at the prompt, for the terminal's copy of the screen.
    static func echo(of command: String) -> [UInt8] {
        let lines = command
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        return Array((lines + "\r\n").utf8)
    }
}

/// Sorts what the shell prints into the screen before the command was typed
/// (login banner and prompt), the command's output, its exit code, and what
/// follows (the fresh shell's prompt). Only the output is shown in the sheet;
/// the terminal gets all of it, minus the typed line.
nonisolated struct QuickActionOutputParser {
    enum Phase: Equatable {
        /// The shell is starting; the command isn't typed yet.
        case waiting
        /// Typed; the shell's echo of it, until the start marker.
        case typed
        case output
        case exitCode
        /// After the end marker: the fresh shell starting.
        case after
    }

    private static let maxHeader = 16 * 1024
    private static let maxHeld = 256 * 1024
    private static let maxOutput = 2 * 1024 * 1024
    private static let maxTail = 64 * 1024

    let script: QuickActionScript
    private(set) var phase = Phase.waiting
    /// What the shell showed before the command was typed.
    private(set) var header: [UInt8] = []
    /// What the command printed. The latest `maxOutput` bytes.
    private(set) var output: [UInt8] = []
    private(set) var tail: [UInt8] = []
    private(set) var exitCode: Int?
    /// How many times `sudo` has asked for a password, when the typed line
    /// had it ask with `passwordMarker`. The marker itself isn't shown.
    private(set) var passwordPrompts = 0

    private var held: [UInt8] = []
    private var skippingBreak = false
    private var digits = ""

    init(script: QuickActionScript) {
        self.script = script
    }

    /// The command is being typed: what comes next is its echo, then its output.
    mutating func commandTyped() {
        guard phase == .waiting else { return }
        phase = .typed
    }

    /// Takes what the shell printed; returns the part to show as output.
    mutating func feed(_ bytes: [UInt8]) -> [UInt8] {
        switch phase {
        case .waiting:
            header.append(contentsOf: bytes)
            if header.count > Self.maxHeader {
                header.removeFirst(header.count - Self.maxHeader)
            }
            return []
        case .typed:
            held.append(contentsOf: bytes)
            guard let range = held.firstRange(of: script.startMarker) else {
                if held.count > Self.maxHeld {
                    held.removeFirst(held.count - Self.maxHeld / 4)
                }
                return []
            }
            let rest = Array(held[range.upperBound...])
            held.removeAll()
            phase = .output
            skippingBreak = true
            return feedOutput(rest)
        case .output:
            return feedOutput(bytes)
        case .exitCode:
            feedExitCode(bytes[...])
            return []
        case .after:
            appendTail(bytes[...])
            return []
        }
    }

    /// The shell ended. Returns anything still held back to show: if the
    /// start marker never came (an unusual shell?), everything it printed,
    /// which likely says what went wrong.
    mutating func finish() -> [UInt8] {
        defer { held.removeAll() }
        switch phase {
        case .waiting:
            return header
        case .typed:
            return header + held
        case .output:
            output.append(contentsOf: held)
            return held
        case .exitCode, .after:
            return []
        }
    }

    private mutating func feedOutput(_ bytes: [UInt8]) -> [UInt8] {
        var data = held + dropLineBreak(bytes)
        held.removeAll()
        var shown: [UInt8] = []
        while true {
            let end = data.firstRange(of: script.endMarker)
            // A password prompt before the end: counted, and left out.
            if let prompt = data.firstRange(of: script.passwordMarker),
               end.map({ prompt.lowerBound < $0.lowerBound }) ?? true {
                shown += data[..<prompt.lowerBound]
                data = Array(data[prompt.upperBound...])
                passwordPrompts += 1
                continue
            }
            if let end {
                shown += data[..<end.lowerBound]
                appendOutput(shown)
                phase = .exitCode
                feedExitCode(data[end.upperBound...])
                return shown
            }
            break
        }
        // Hold back what could be the start of a marker, until the rest arrives.
        let keep = max(
            Self.overlap(of: data, withStartOf: script.endMarker),
            Self.overlap(of: data, withStartOf: script.passwordMarker)
        )
        if keep > 0 {
            held = Array(data.suffix(keep))
            data.removeLast(keep)
        }
        shown += data
        appendOutput(shown)
        return shown
    }

    private mutating func feedExitCode(_ bytes: ArraySlice<UInt8>) {
        for index in bytes.indices {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\n") {
                exitCode = Int(digits) ?? 0
                phase = .after
                appendTail(bytes[(index + 1)...])
                return
            }
            if (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-") {
                digits.append(Character(UnicodeScalar(byte)))
            }
        }
    }

    private mutating func appendOutput(_ bytes: [UInt8]) {
        output.append(contentsOf: bytes)
        if output.count > Self.maxOutput {
            output.removeFirst(output.count - Self.maxOutput)
        }
    }

    private mutating func appendTail(_ bytes: ArraySlice<UInt8>) {
        tail.append(contentsOf: bytes)
        if tail.count > Self.maxTail {
            tail.removeFirst(tail.count - Self.maxTail)
        }
    }

    /// Drops the line break that ends the start marker's line.
    private mutating func dropLineBreak(_ bytes: [UInt8]) -> [UInt8] {
        guard skippingBreak else { return bytes }
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\r"):
                index += 1
            case UInt8(ascii: "\n"):
                skippingBreak = false
                return Array(bytes[(index + 1)...])
            default:
                skippingBreak = false
                return Array(bytes[index...])
            }
        }
        return []
    }

    /// How many bytes at the end of `data` match the start of `marker`.
    private static func overlap(of data: [UInt8], withStartOf marker: [UInt8]) -> Int {
        let longest = min(data.count, marker.count - 1)
        guard longest > 0 else { return 0 }
        for length in stride(from: longest, through: 1, by: -1)
        where data.suffix(length).elementsEqual(marker.prefix(length)) {
            return length
        }
        return 0
    }
}
