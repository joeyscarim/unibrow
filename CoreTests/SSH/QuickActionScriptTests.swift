import Foundation
import Testing

/// What a quick action shows of what its shell prints: only the command's
/// own output, with its exit code read off the end. Nothing here needs a
/// server; `TerminalServerTests` runs the real thing.
@MainActor
@Suite
struct QuickActionScriptTests {
    private let script = QuickActionScript(id: "abc")

    private func bytes(_ text: String) -> [UInt8] {
        Array(text.utf8)
    }

    private func text(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self)
    }

    /// Feeds the pieces one at a time and returns everything shown.
    private func feed(_ pieces: [String], to parser: inout QuickActionOutputParser) -> String {
        pieces.reduce(into: "") { shown, piece in shown += text(parser.feed(bytes(piece))) }
    }

    // MARK: The typed line

    @Test func theTypedLineHidesTheCommandAndNeverSpellsAMarker() {
        let command = "echo 'it''s' \"$HOME\" \\ done"
        let line = script.typedLine(for: command)

        // A leading space keeps it out of the shell's history; Return runs it.
        #expect(line.hasPrefix(" "))
        #expect(line.hasSuffix("\r"))
        #expect(line.filter { $0 == "\r" }.count == 1)
        // The command travels as base64, so nothing in it can end the quoting.
        #expect(line.contains(Data(command.utf8).base64EncodedString()))
        #expect(!line.contains(command))
        // The shell's echo of the line must not look like the markers.
        #expect(!line.contains(text(script.startMarker)))
        #expect(!line.contains(text(script.endMarker)))
    }

    @Test func sudoIsAskedToMarkItsPromptOnlyWhenPasswordsAreAnswered() {
        let plain = script.typedLine(for: "sudo true")
        #expect(!plain.contains("SUDO_PROMPT"))

        let answering = script.typedLine(for: "sudo true", answeringPasswords: true)
        // Exported for sh, bash and zsh (zsh doesn't hand on what's put in
        // front of `eval`), and for fish; gone again before the fresh shell.
        #expect(answering.contains("export SUDO_PROMPT="))
        #expect(answering.contains("set -lx SUDO_PROMPT "))
        #expect(answering.contains("unset SUDO_PROMPT; exec $SHELL -l"))
        #expect(!answering.contains(text(script.passwordMarker)))
    }

    @Test func aCommandOfSeveralLinesIsTypedWithUnixLineEndings() {
        let line = script.typedLine(for: "one\r\ntwo")
        #expect(line.contains(Data("one\ntwo".utf8).base64EncodedString()))
    }

    @Test func eachRunHasMarkersOfItsOwn() {
        let first = QuickActionScript()
        let second = QuickActionScript()
        #expect(first.startMarker != second.startMarker)
        #expect(first.endMarker != second.endMarker)
    }

    @Test func theCommandIsEchoedTheWayATerminalShowsIt() {
        #expect(text(QuickActionScript.echo(of: "one\ntwo")) == "one\r\ntwo\r\n")
        #expect(text(QuickActionScript.echo(of: "one\r\ntwo")) == "one\r\ntwo\r\n")
    }

    // MARK: Sorting out what the shell prints

    @Test func onlyWhatTheCommandPrintedIsShown() {
        var parser = QuickActionOutputParser(script: script)
        #expect(parser.feed(bytes("Last login: today\r\nsam@nas ~ % ")).isEmpty)
        #expect(parser.phase == .waiting)

        parser.commandTyped()
        // The shell's echo of the typed line, whose markers are in two parts.
        #expect(parser.feed(bytes(" eval 'printf \"%s%s\\n\" UNIBROW_ abcS; …; printf \"%s%s:%s\\n\" UNIBROW_ abcE'\r\n")).isEmpty)
        #expect(parser.phase == .typed)

        let shown = parser.feed(bytes("UNIBROW_abcS\r\nhello\r\nworld\r\nUNIBROW_abcE:0\r\nsam@nas ~ % "))
        #expect(text(shown) == "hello\r\nworld\r\n")
        #expect(text(parser.output) == "hello\r\nworld\r\n")
        #expect(parser.exitCode == 0)
        #expect(parser.phase == .after)
        // The rest is kept for a terminal that carries on in the same shell.
        #expect(text(parser.header) == "Last login: today\r\nsam@nas ~ % ")
        #expect(text(parser.tail) == "sam@nas ~ % ")
    }

    @Test func markersAndTheExitCodeCanArriveInPieces() {
        var parser = QuickActionOutputParser(script: script)
        parser.commandTyped()
        let shown = feed(["UNIBROW_ab", "cS\r", "\nout", "put\r\nUNIBR", "OW_abcE:", "12", "7\r\n$ "], to: &parser)
        #expect(shown == "output\r\n")
        #expect(parser.exitCode == 127)
        #expect(text(parser.tail) == "$ ")
    }

    @Test func outputThatOnlyLooksLikeTheEndIsStillShown() {
        var parser = QuickActionOutputParser(script: script)
        parser.commandTyped()
        // Held back while it could be the marker, then shown once it isn't.
        #expect(feed(["UNIBROW_abcS\r\nUNIBROW_", "abX\r\n"], to: &parser) == "UNIBROW_abX\r\n")
        #expect(parser.exitCode == nil)
        #expect(parser.phase == .output)
    }

    @Test func passwordPromptsAreCountedAndLeftOut() {
        var parser = QuickActionOutputParser(script: script)
        parser.commandTyped()
        let shown = feed([
            "UNIBROW_abcS\r\nbefore\r\nUNIBROW_abcP:", "\r\nSorry, try again.\r\nUNIBR", "OW_abcP", ":\r\nafter\r\n",
            "UNIBROW_abcE:0\r\n$ ",
        ], to: &parser)
        #expect(shown == "before\r\n\r\nSorry, try again.\r\n\r\nafter\r\n")
        #expect(parser.passwordPrompts == 2)
        #expect(parser.exitCode == 0)
    }

    @Test func aPromptMarkerAfterTheEndIsNotAPrompt() {
        var parser = QuickActionOutputParser(script: script)
        parser.commandTyped()
        _ = feed(["UNIBROW_abcS\r\nUNIBROW_abcE:0\r\nUNIBROW_abcP:"], to: &parser)
        #expect(parser.passwordPrompts == 0)
        #expect(parser.exitCode == 0)
    }

    @Test func anExitCodeCanBeNegativeAndWhatFollowsIsKept() {
        var parser = QuickActionOutputParser(script: script)
        parser.commandTyped()
        #expect(feed(["UNIBROW_abcS\r\nUNIBROW_abcE:-1\r\nprompt> ", "more"], to: &parser).isEmpty)
        #expect(parser.exitCode == -1)
        #expect(text(parser.tail) == "prompt> more")
    }

    @Test func whatWasPrintedBeforeTheCommandIsNeverShown() {
        var parser = QuickActionOutputParser(script: script)
        // A banner that happens to hold the marker: the command isn't typed yet.
        #expect(parser.feed(bytes("UNIBROW_abcS\r\nbanner\r\n")).isEmpty)
        #expect(parser.phase == .waiting)
        #expect(parser.output.isEmpty)
    }

    @Test func aShellThatEndsEarlyShowsEverythingItSaid() {
        // Before the command was typed.
        var early = QuickActionOutputParser(script: script)
        _ = early.feed(bytes("This account is currently not available.\r\n"))
        #expect(text(early.finish()) == "This account is currently not available.\r\n")

        // Typed, but the start marker never came: an unusual shell, say.
        var typed = QuickActionOutputParser(script: script)
        _ = typed.feed(bytes("$ "))
        typed.commandTyped()
        _ = typed.feed(bytes("eval: command not found\r\n"))
        #expect(text(typed.finish()) == "$ eval: command not found\r\n")

        // In the middle of the output, with part of it held back.
        var running = QuickActionOutputParser(script: script)
        running.commandTyped()
        #expect(text(running.feed(bytes("UNIBROW_abcS\r\nhalf UNI"))) == "half ")
        #expect(text(running.finish()) == "UNI")
        #expect(text(running.output) == "half UNI")
        #expect(running.exitCode == nil)
    }

    // MARK: Plain text of the output

    @Test func colorsAndCursorCodesAreLeftOutOfCopiedOutput() {
        let colored = "\u{1B}[1;31mred\u{1B}[0m\r\nnext\rline\u{1B}]0;a title\u{07} end\u{1B}[2K"
        #expect(QuickActionRun.strippingEscapes(colored) == "red\nnext\nline end")
    }

    @Test func copiedOutputKeepsTheLatestCharacters() {
        var output = CommandOutput()
        output.append("start\n")
        #expect(output.text == "start\n")

        // Well past the limit, in pieces, with characters of more than one byte.
        let piece = String(repeating: "é", count: 999) + "\n"
        for _ in 0..<1_000 { output.append(piece) }
        output.append("end")
        #expect(output.text.count == QuickActionRun.maxOutput)
        #expect(output.text.hasSuffix(piece + "end"))
        #expect(!output.text.contains("start"))
    }

    @Test func shortcutsRunTheCommandInALoginShell() {
        #expect(QuickActionRun.commandLine(for: "echo it's\r\ndone") == "exec $SHELL -l -c 'echo it'\\''s\ndone'")
    }
}
