import Foundation
import Testing

/// The touchpad and Mac keyboard: what the phone sends, and what the script on
/// the Mac makes of it. The script runs for real here, but with posting
/// swapped for a recorder, so this Mac's pointer and keys are left alone.
@Suite
struct RemoteMacTests {
    typealias Command = RemoteMacScript.Command

    // MARK: Lines

    @Test func commandsShareALine() {
        let line = RemoteMacScript.line(for: [
            .move(dx: 3, dy: -2), .scroll(dx: 0, dy: 12), .click(right: true, count: 1),
            .buttonDown, .buttonUp, .type("hé"), .key(code: 8, modifiers: .command, text: "c"),
        ])
        #expect(line == "m 3 -2;s 0 12;c r 1;d;u;t aMOp;k 8 1048576 Yw==")
        #expect(!line.contains("\n"))
    }

    @Test func readsTheScriptsAnswers() {
        let marker = RemoteMacScript.marker
        #expect(RemoteMacScript.Reply(marker + "ready") == .ready)
        #expect(RemoteMacScript.Reply(marker + "done\r") == .done)
        #expect(RemoteMacScript.Reply(marker + "untrusted") == .untrusted)
        #expect(RemoteMacScript.Reply(marker + "not-mac") == .notMac)
        #expect(RemoteMacScript.Reply("anything else") == .other)
    }

    // MARK: Keys from the terminal view

    @Test func textIsTyped() {
        #expect(TerminalKeyTranslator.commands(for: Array("héllo 😀".utf8)) == [.type("héllo 😀")])
    }

    @Test func terminalKeysBecomeMacKeys() {
        func keys(_ bytes: [UInt8]) -> [Command] { TerminalKeyTranslator.commands(for: bytes) }
        #expect(keys([0x0D]) == [.key(code: MacKeyCode.returnKey, modifiers: [], text: nil)])
        #expect(keys([0x7F]) == [.key(code: MacKeyCode.delete, modifiers: [], text: nil)])
        #expect(keys([0x09]) == [.key(code: MacKeyCode.tab, modifiers: [], text: nil)])
        #expect(keys([0x1B]) == [.key(code: MacKeyCode.escape, modifiers: [], text: nil)])
        #expect(keys(Array("\u{1B}[A".utf8)) == [.key(code: MacKeyCode.up, modifiers: [], text: nil)])
        #expect(keys(Array("\u{1B}OD".utf8)) == [.key(code: MacKeyCode.left, modifiers: [], text: nil)])
        #expect(keys(Array("\u{1B}[1;5C".utf8)) == [.key(code: MacKeyCode.right, modifiers: .control, text: nil)])
        #expect(keys(Array("\u{1B}[3~".utf8)) == [.key(code: MacKeyCode.forwardDelete, modifiers: [], text: nil)])
        // Control-C, and alt-b (the terminal's ESC b).
        #expect(keys([0x03]) == [.key(code: 8, modifiers: .control, text: "c")])
        #expect(keys(Array("\u{1B}b".utf8)) == [.key(code: 11, modifiers: .option, text: "b")])
    }

    @Test func keysSplitTheText() {
        #expect(TerminalKeyTranslator.commands(for: Array("ab\rc".utf8)) == [
            .type("ab"), .key(code: MacKeyCode.returnKey, modifiers: [], text: nil), .type("c"),
        ])
    }

    @Test func theKeyBarsModifiersHoldTheFirstKeyOnly() {
        #expect(TerminalKeyTranslator.commands(for: Array("cv".utf8), modifiers: .command) == [
            .key(code: 8, modifiers: .command, text: "c"), .type("v"),
        ])
        // ⌘⇧T: a capital letter brings shift along.
        #expect(TerminalKeyTranslator.commands(for: Array("T".utf8), modifiers: .command) == [
            .key(code: 17, modifiers: [.command, .shift], text: "T"),
        ])
        #expect(TerminalKeyTranslator.commands(for: [0x0D], modifiers: .command) == [
            .key(code: MacKeyCode.returnKey, modifiers: .command, text: nil),
        ])
    }

    @Test func shiftedSymbolsUseTheirKey() {
        #expect(MacKeyCode.key(for: "?")! == (44, true))
        #expect(MacKeyCode.key(for: "/")! == (44, false))
        #expect(MacKeyCode.key(for: "é") == nil)
    }

    // MARK: The script on the Mac

    /// Runs the script with each event it would post written out instead:
    /// `type x y flags keycode clicks [characters]`.
    private func events(for lines: [String]) throws -> (replies: [String], events: [String]) {
        let real = "function post(event) { $.CGEventPost($.kCGHIDEventTap, event); }"
        let recorder = """
            function post(event) {
              var t = $.CGEventGetType(event), l = $.CGEventGetLocation(event);
              var parts = ["event", t, Math.round(l.x), Math.round(l.y), $.CGEventGetFlags(event),
                $.CGEventGetIntegerValueField(event, $.kCGKeyboardEventKeycode),
                $.CGEventGetIntegerValueField(event, $.kCGMouseEventClickState)];
              if (t == 10 || t == 11) parts.push("[" + $.NSEvent.eventWithCGEvent(event).characters.js + "]");
              if (t == 22) parts.push($.CGEventGetIntegerValueField(event, $.kCGScrollWheelEventPointDeltaAxis1));
              say(parts.join(" "));
            }
            """
        // The pointer's size is recorded too, rather than changed.
        let realScale = "function setPointerScale(scale) { $.CGSSetCursorScale($.CGSMainConnectionID(), scale); }"
        let scaleRecorder = "function setPointerScale(scale) { say(\"scale \" + scale); }"
        #expect(RemoteMacScript.javaScript.contains(real))
        #expect(RemoteMacScript.javaScript.contains(realScale))
        let script = RemoteMacScript.javaScript
            .replacingOccurrences(of: real, with: recorder)
            .replacingOccurrences(of: realScale, with: scaleRecorder)
            // Bigger than any Mac's own, which may be enlarged right now by a real session.
            .replacingOccurrences(of: "var bigPointer = 2.5,", with: "var bigPointer = 100,")
            // Its own file, so a run here never meets a real session's.
            .replacingOccurrences(of: "\"unibrow-pointer-size\"", with: "\"unibrow-pointer-size-test-\(UUID().uuidString)\"")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data(lines.map { $0 + "\n" }.joined().utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let marker = RemoteMacScript.marker
        let said = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) }
        return (said.filter { !$0.hasPrefix("event ") }, said.filter { $0.hasPrefix("event ") })
    }

    @Test func theScriptAnswersEachLine() throws {
        let (replies, _) = try events(for: ["m 0 0", "m 0 0;m 0 0", ""])
        #expect(replies.filter { $0 == "ready" }.count == 1)
        #expect(replies.filter { $0 == "done" }.count == 3)
    }

    @Test func thePointerIsBiggerWhileTheScriptRuns() throws {
        let (replies, _) = try events(for: ["m 0 0"])
        let scales = replies.filter { $0.hasPrefix("scale ") }
        // Bigger before it's ready, back to this Mac's own size at the end.
        #expect(scales.first == "scale 100")
        #expect(scales.count == 2)
        #expect(replies.firstIndex(of: "scale 100")! < replies.firstIndex(of: "ready")!)
        #expect(replies.last?.hasPrefix("scale ") == true)
    }

    @Test func theScriptPostsPointerEvents() throws {
        let (_, events) = try events(for: ["m 4 4;c l 2;c r 1;d;m 1 0;u;s 2 -7"])
        let types = events.map { $0.split(separator: " ")[1] }
        // Moved, left down/up twice, right down/up, down, dragged, up, scroll.
        #expect(types == ["5", "1", "2", "1", "2", "3", "4", "1", "6", "2", "22"])
        // A double-click's second press counts as the second click.
        #expect(events[3].split(separator: " ")[6] == "2")
        // Clicks land where the move left the pointer.
        let at = { (event: String) in event.split(separator: " ")[2...3].joined(separator: " ") }
        #expect(at(events[1]) == at(events[0]))
        #expect(events.last!.hasSuffix(" -7"))
    }

    @Test func theScriptTypesAndPressesKeys() throws {
        let typed = Data("hé😀".utf8).base64EncodedString()
        let c = Data("c".utf8).base64EncodedString()
        let (_, events) = try events(for: ["t \(typed)", "k 8 1048576 \(c)"])
        func characters(_ type: String) -> [String] {
            events.filter { $0.split(separator: " ")[1] == type }.compactMap { event in
                event.range(of: "[").map { String(event[$0.upperBound...].dropLast()) }
            }
        }
        // A key down for each character, emoji whole, and a key up after each.
        #expect(Array(characters("10").prefix(3)) == ["h", "é", "😀"])
        #expect(characters("11").count == 4)
        // ⌘C: command down, C down and up holding command, command up.
        let keys = events.suffix(4).map { $0.split(separator: " ") }
        #expect(keys.map { $0[5] } == ["55", "8", "8", "55"])
        #expect(keys[1][4] == "1048576")
        #expect(characters("10").last == "c")
    }
}
