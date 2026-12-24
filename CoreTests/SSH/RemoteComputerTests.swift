import Foundation
import Testing

/// The touchpad and its keyboard: what the phone sends, and what the scripts on
/// a Mac and on Linux make of it. The scripts run for real here, but with
/// posting swapped for a recorder, so this Mac's pointer and keys are left
/// alone (and Linux's needs no device).
@Suite
struct RemoteComputerTests {
    typealias Command = RemoteComputerScript.Command

    // MARK: Lines

    @Test func commandsShareALine() {
        let line = RemoteComputerScript.line(for: [
            .move(dx: 3, dy: -2), .scroll(dx: 0, dy: 12), .click(right: true, count: 1),
            .buttonDown, .buttonUp, .type("hé"), .key(code: 8, modifiers: .command, text: "c"),
        ])
        #expect(line == "m 3 -2;s 0 12;c r 1;d;u;t aMOp;k 8 1048576 Yw==")
        #expect(!line.contains("\n"))
    }

    @Test func readsTheScriptsAnswers() {
        let marker = RemoteComputerScript.marker
        #expect(RemoteComputerScript.Reply(marker + "ready mac") == .ready(.mac))
        #expect(RemoteComputerScript.Reply(marker + "ready linux") == .ready(.linux))
        #expect(RemoteComputerScript.Reply(marker + "done\r") == .done)
        #expect(RemoteComputerScript.Reply(marker + "untrusted") == .untrusted)
        #expect(RemoteComputerScript.Reply(marker + "unsupported system") == .unsupported(.system))
        #expect(RemoteComputerScript.Reply(marker + "unsupported no-python") == .unsupported(.noPython))
        #expect(RemoteComputerScript.Reply(marker + "unsupported no-uinput") == .unsupported(.noUinput))
        #expect(RemoteComputerScript.Reply(marker + "ready") == .other)
        #expect(RemoteComputerScript.Reply(marker + "ready windows") == .other)
        #expect(RemoteComputerScript.Reply("ready mac") == .other)
        #expect(RemoteComputerScript.Reply("anything else") == .other)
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
        #expect(RemoteComputerScript.javaScript.contains(real))
        #expect(RemoteComputerScript.javaScript.contains(realScale))
        let script = RemoteComputerScript.javaScript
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

        let marker = RemoteComputerScript.marker
        let said = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) }
        return (said.filter { !$0.hasPrefix("event ") }, said.filter { $0.hasPrefix("event ") })
    }

    @Test func theScriptAnswersEachLine() throws {
        let (replies, _) = try events(for: ["m 0 0", "m 0 0;m 0 0", ""])
        #expect(replies.filter { $0 == "ready mac" }.count == 1)
        #expect(replies.filter { $0 == "done" }.count == 3)
    }

    @Test func thePointerIsBiggerWhileTheScriptRuns() throws {
        let (replies, _) = try events(for: ["m 0 0"])
        let scales = replies.filter { $0.hasPrefix("scale ") }
        // Bigger before it's ready, back to this Mac's own size at the end.
        #expect(scales.first == "scale 100")
        #expect(scales.count == 2)
        #expect(replies.firstIndex(of: "scale 100")! < replies.firstIndex(of: "ready mac")!)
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

    // MARK: Which script runs

    /// The script's first answer on a machine whose `uname` says `system`,
    /// with only the given commands on its PATH.
    private func firstReply(onSystem system: String, alsoHaving tools: [String] = []) throws -> String? {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("unibrow-remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        for (name, body) in [("uname", "echo \(system)")] + tools.map({ ($0, "exit 0") }) {
            let url = bin.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", RemoteComputerScript.script]
        process.environment = ["PATH": bin.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init)
    }

    @Test func linuxWithoutWhatItNeedsSaysWhat() throws {
        let marker = RemoteComputerScript.marker
        #expect(try firstReply(onSystem: "Linux") == marker + "unsupported no-python")
        // This Mac has no /dev/uinput, so a Linux with Python stops there.
        #expect(try firstReply(onSystem: "Linux", alsoHaving: ["python3"]) == marker + "unsupported no-uinput")
        #expect(try firstReply(onSystem: "FreeBSD") == marker + "unsupported system")
    }

    // MARK: The script on Linux

    /// Runs the Linux script with no device: each batch it would write comes
    /// out as `event type:code:value ...` (the closing sync left off).
    private func linuxEvents(for lines: [String]) throws -> (replies: [String], events: [[String]]) {
        let realSend = #"    os.write(fd, b"".join(struct.pack("llHHi", 0, 0, *e) for e in events + [(EV_SYN, 0, 0)]))"#
        let recorder = #"    say("event " + " ".join("%d:%d:%d" % e for e in events))"#
        let realOpen = "fd = open_device()"
        let script = RemoteComputerScript.python
        #expect(script.contains(realSend))
        #expect(script.contains(realOpen))
        let swapped = script
            .replacingOccurrences(of: realSend, with: recorder)
            .replacingOccurrences(of: realOpen, with: "fd = None")
            .replacingOccurrences(of: "PAUSE = 0.004", with: "PAUSE = 0")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-u", "-c", swapped]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data(lines.map { $0 + "\n" }.joined().utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let marker = RemoteComputerScript.marker
        let said = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) }
        return (
            said.filter { !$0.hasPrefix("event") },
            said.filter { $0.hasPrefix("event") }.map { $0.split(separator: " ").dropFirst().map(String.init) }
        )
    }

    /// evdev's numbers, as the events show them.
    private func key(_ code: Int, _ down: Bool) -> [String] { ["1:\(code):\(down ? 1 : 0)"] }

    @Test func theLinuxScriptAnswersEachLine() throws {
        let (replies, _) = try linuxEvents(for: ["m 0 0", "m 0 0;m 0 0", ""])
        #expect(replies.first == "ready linux")
        #expect(replies.filter { $0 == "done" }.count == 3)
    }

    @Test func theLinuxScriptMovesAndClicks() throws {
        let (_, events) = try linuxEvents(for: ["m 4 -3;m 0 2;c l 2;c r 1;d;m 1 0;u"])
        let left = 0x110, right = 0x111
        #expect(events == [
            ["2:0:4", "2:1:-3"], ["2:1:2"],
            key(left, true), key(left, false), key(left, true), key(left, false),
            key(right, true), key(right, false),
            key(left, true), ["2:0:1"], key(left, false),
        ])
    }

    @Test func theLinuxScriptLetsGoOfADragWhenItEnds() throws {
        let (_, events) = try linuxEvents(for: ["d;m 5 5"])
        #expect(events.last == key(0x110, false))
    }

    @Test func theLinuxScriptScrollsFinelyAndByTheNotch() throws {
        // Content down is the wheel up; content right is the wheel left.
        let (_, events) = try linuxEvents(for: ["s 0 40", "s 0 30", "s 5 0"])
        #expect(events == [["2:11:80"], ["2:11:60", "2:8:1"], ["2:12:-10"]])
    }

    @Test func theLinuxScriptTypesByTheUSKeys() throws {
        let typed = Data("hI?é😀 ".utf8).base64EncodedString()
        let (_, events) = try linuxEvents(for: ["t \(typed)"])
        let shift = 42
        #expect(events == [
            key(35, true), key(35, false),
            key(shift, true), key(23, true), key(23, false), key(shift, false),
            key(shift, true), key(53, true), key(53, false), key(shift, false),
            // é and the emoji have no key, so they're left out.
            key(57, true), key(57, false),
        ])
    }

    @Test func theLinuxScriptPressesShortcuts() throws {
        func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
        let commands: [Command] = [
            .key(code: 8, modifiers: .control, text: "c"),
            .key(code: MacKeyCode.left, modifiers: .option, text: nil),
            .key(code: MacKeyCode.f11, modifiers: [], text: nil),
            .key(code: MacKeyCode.space, modifiers: .command, text: nil),
            .key(code: MacKeyCode.returnKey, modifiers: [], text: nil),
        ]
        let (_, events) = try linuxEvents(for: [RemoteComputerScript.line(for: commands)])
        let ctrl = 29, alt = 56, superKey = 125
        #expect(events == [
            key(ctrl, true), key(46, true), key(46, false), key(ctrl, false),
            key(alt, true), key(105, true), key(105, false), key(alt, false),
            key(87, true), key(87, false),
            key(superKey, true), key(57, true), key(57, false), key(superKey, false),
            key(28, true), key(28, false),
        ])
    }
}
