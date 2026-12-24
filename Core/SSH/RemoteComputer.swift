import Foundation
import Combine
import Citadel
import NIOCore

/// Moves, clicks and scrolls the pointer of a Mac or a Linux PC over SSH, and
/// types on it. The terminal's touchpad and its keyboard drive it.
///
/// It runs one small script on the computer, on its own channel beside the
/// shell (see `RemoteComputerScript`): on a Mac `osascript` posting the events
/// itself, on Linux Python making a virtual mouse and keyboard. Nothing needs
/// installing and nothing starts per event. The computer answers each line it
/// has acted on, and only a couple of lines are in flight at a time: movement
/// made meanwhile adds up and goes in the next one, so a slow network never
/// leaves the pointer catching up. While the script starts, what's done on
/// the touchpad waits and goes once it's ready, so it starts out of sight.
@MainActor
final class RemoteComputer: ObservableObject {
    enum State: Equatable {
        case stopped
        case starting
        case ready
        /// The script can't control this machine.
        case unsupported(RemoteComputerScript.Unsupported)
        case failed(String)
    }

    enum Click {
        case left
        case right
        case double
    }

    @Published private(set) var state = State.stopped
    /// Known once the script is ready.
    @Published private(set) var system: RemoteSystem?
    /// macOS hasn't let SSH control the computer, so nothing will happen on it.
    @Published private(set) var needsAccessibility = false

    /// Lines sent but not yet answered, at most.
    private static let window = 2

    private let openLease: () async throws -> SSHLease
    private var lease: SSHLease?
    private var stdin: TTYStdinWriter?
    private var task: Task<Void, Never>?
    private var runID: UUID?

    private var queue: [Pending] = []
    private var inFlight = 0
    private var isDragging = false
    /// Movement and scrolling under a whole point, kept for the next one.
    private var moveRemainder = (x: 0.0, y: 0.0)
    private var scrollRemainder = (x: 0.0, y: 0.0)

    /// `openLease` claims the machine's connection (the terminal session's).
    init(openLease: @escaping () async throws -> SSHLease) {
        self.openLease = openLease
    }

    func start() {
        switch state {
        case .starting, .ready:
            return
        case .stopped, .unsupported, .failed:
            break
        }
        state = .starting
        let id = UUID()
        runID = id
        task = Task { [weak self] in await self?.run(id) }
    }

    func stop() {
        runID = nil
        task?.cancel()
        task = nil
        stdin = nil
        lease?.release()
        lease = nil
        reset()
        state = .stopped
    }

    // MARK: - Pointer

    /// Moves the pointer by this many points (fractions add up). While a drag
    /// is held, this drags.
    func move(dx: Double, dy: Double) {
        guard let (x, y) = whole(dx, dy, &moveRemainder) else { return }
        if case .command(.move(let lastX, let lastY))? = queue.last {
            queue[queue.count - 1] = .command(.move(dx: lastX + x, dy: lastY + y))
        } else {
            enqueue(.move(dx: x, dy: y))
        }
        flush()
    }

    /// Scrolls by this many points: positive `dy` moves the content down, as
    /// a finger sliding down a page does.
    func scroll(dx: Double, dy: Double) {
        guard let (x, y) = whole(dx, dy, &scrollRemainder) else { return }
        if case .command(.scroll(let lastX, let lastY))? = queue.last {
            queue[queue.count - 1] = .command(.scroll(dx: lastX + x, dy: lastY + y))
        } else {
            enqueue(.scroll(dx: x, dy: y))
        }
        flush()
    }

    func click(_ click: Click) {
        switch click {
        case .left: enqueue(.click(right: false, count: 1))
        case .right: enqueue(.click(right: true, count: 1))
        case .double: enqueue(.click(right: false, count: 2))
        }
        flush()
    }

    /// Holds the button down; moves until `endDrag` drag what's under the pointer.
    func beginDrag() {
        guard isTakingInput, !isDragging else { return }
        isDragging = true
        enqueue(.buttonDown)
        flush()
    }

    func endDrag() {
        guard isDragging else { return }
        isDragging = false
        enqueue(.buttonUp)
        flush()
    }

    // MARK: - Keyboard

    /// Types text and presses keys, in order.
    func send(_ commands: [RemoteComputerScript.Command]) {
        for command in commands {
            enqueue(command)
        }
        flush()
    }

    /// Presses one of YouTube's (or the browser's) shortcuts, as the computer
    /// has it.
    func press(_ shortcut: YouTubeShortcut) {
        guard isTakingInput else { return }
        queue.append(.shortcut(shortcut))
        flush()
    }

    // MARK: - Sending

    /// Ready, or starting (what comes meanwhile waits in the queue).
    private var isTakingInput: Bool {
        state == .ready || state == .starting
    }

    private func whole(_ dx: Double, _ dy: Double, _ remainder: inout (x: Double, y: Double)) -> (Int, Int)? {
        guard isTakingInput else { return nil }
        remainder.x += dx
        remainder.y += dy
        let x = Int(remainder.x.rounded(.towardZero))
        let y = Int(remainder.y.rounded(.towardZero))
        guard x != 0 || y != 0 else { return nil }
        remainder.x -= Double(x)
        remainder.y -= Double(y)
        return (x, y)
    }

    private func enqueue(_ command: RemoteComputerScript.Command) {
        guard isTakingInput else { return }
        queue.append(.command(command))
    }

    private func flush() {
        guard state == .ready, let system, inFlight < Self.window, !queue.isEmpty, let stdin else { return }
        let line = RemoteComputerScript.line(for: queue.map { $0.command(on: system) })
        queue.removeAll()
        inFlight += 1
        Task {
            try? await stdin.write(ByteBuffer(string: line + "\n"))
        }
    }

    private func reset() {
        queue.removeAll()
        inFlight = 0
        isDragging = false
        moveRemainder = (0, 0)
        scrollRemainder = (0, 0)
    }

    // MARK: - Channel

    private func run(_ id: UUID) async {
        var lineBuffer: [UInt8] = []
        do {
            let lease = try await openLease()
            guard runID == id, !Task.isCancelled else {
                lease.release()
                return
            }
            self.lease = lease
            try await lease.client.withExec(RemoteComputerScript.command) { inbound, outbound in
                guard self.runID == id else { return }
                self.stdin = outbound
                for try await chunk in inbound {
                    guard self.runID == id else { return }
                    switch chunk {
                    case .stdout(let buffer), .stderr(let buffer):
                        lineBuffer.append(contentsOf: buffer.readableBytesView)
                    }
                    while let end = lineBuffer.firstIndex(of: UInt8(ascii: "\n")) {
                        let line = String(decoding: lineBuffer[..<end], as: UTF8.self)
                        lineBuffer.removeSubrange(...end)
                        self.received(line)
                    }
                }
            }
            ended(id, error: nil)
        } catch {
            ended(id, error: error)
        }
    }

    private func received(_ line: String) {
        switch RemoteComputerScript.Reply(line) {
        case .ready(let system):
            // What was done while it started goes now.
            self.system = system
            inFlight = 0
            state = .ready
            flush()
        case .untrusted:
            needsAccessibility = true
        case .done:
            inFlight = max(0, inFlight - 1)
            flush()
        case .unsupported(let reason):
            reset()
            state = .unsupported(reason)
        case .other:
            break
        }
    }

    private func ended(_ id: UUID, error: Error?) {
        guard runID == id else { return }
        runID = nil
        task = nil
        stdin = nil
        lease?.release()
        lease = nil
        reset()
        if case .unsupported = state { return }
        state = error.map { .failed(SSHSession.describe($0)) }
            ?? .failed("The computer stopped taking input.")
    }

    /// Waiting to go. A shortcut becomes its keys once the script is ready,
    /// when it's known which computer it's for.
    private enum Pending {
        case command(RemoteComputerScript.Command)
        case shortcut(YouTubeShortcut)

        func command(on system: RemoteSystem) -> RemoteComputerScript.Command {
            switch self {
            case .command(let command): command
            case .shortcut(let shortcut): shortcut.command(on: system)
            }
        }
    }
}

/// The kind of computer `RemoteComputer` controls.
nonisolated enum RemoteSystem: String, Equatable {
    case mac
    case linux
}

/// Modifier keys held for a key pressed on the computer. On Linux, ⌥ is Alt
/// and ⌘ is the Super (Windows) key.
nonisolated struct MacModifiers: OptionSet, Hashable {
    let rawValue: Int

    static let shift = MacModifiers(rawValue: 1 << 0)
    static let control = MacModifiers(rawValue: 1 << 1)
    static let option = MacModifiers(rawValue: 1 << 2)
    static let command = MacModifiers(rawValue: 1 << 3)

    /// The `CGEventFlags` bits for them.
    var eventFlags: UInt64 {
        var flags: UInt64 = 0
        if contains(.shift) { flags |= 0x20000 }
        if contains(.control) { flags |= 0x40000 }
        if contains(.option) { flags |= 0x80000 }
        if contains(.command) { flags |= 0x100000 }
        return flags
    }
}

/// Mac virtual key codes (as on a US keyboard). Keys go to the computer as
/// these, Linux's included: its script turns them into its own.
nonisolated enum MacKeyCode {
    static let returnKey = 36
    static let tab = 48
    static let space = 49
    static let delete = 51
    static let escape = 53
    static let f11 = 103
    static let home = 115
    static let pageUp = 116
    static let forwardDelete = 117
    static let end = 119
    static let pageDown = 121
    static let left = 123
    static let right = 124
    static let down = 125
    static let up = 126

    /// The key that types this character on a US keyboard, and whether shift
    /// is needed for it. Shortcuts like ⌘C are matched by key, so a key held
    /// with a modifier needs its real code.
    static func key(for character: Character) -> (code: Int, shift: Bool)? {
        if let code = unshifted[character] { return (code, false) }
        if let base = shifted[character], let code = unshifted[base] { return (code, true) }
        if character.isUppercase, let lower = character.lowercased().first, let code = unshifted[lower] {
            return (code, true)
        }
        return nil
    }

    private static let unshifted: [Character: Int] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "`": 50, " ": 49,
    ]

    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
        "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";",
        "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]
}

/// What runs on the computer for `RemoteComputer`, and the lines it's sent.
nonisolated enum RemoteComputerScript {
    enum Command: Equatable {
        /// Relative, in points. Drags while the button is down.
        case move(dx: Int, dy: Int)
        /// In points; positive `dy` moves the content down.
        case scroll(dx: Int, dy: Int)
        case click(right: Bool, count: Int)
        case buttonDown
        case buttonUp
        case type(String)
        /// A key press with modifiers; `text` is what it types, if anything.
        case key(code: Int, modifiers: MacModifiers, text: String?)

        var wire: String {
            switch self {
            case .move(let dx, let dy): "m \(dx) \(dy)"
            case .scroll(let dx, let dy): "s \(dx) \(dy)"
            case .click(let right, let count): "c \(right ? "r" : "l") \(count)"
            case .buttonDown: "d"
            case .buttonUp: "u"
            case .type(let text): "t " + Data(text.utf8).base64EncodedString()
            case .key(let code, let modifiers, let text):
                "k \(code) \(modifiers.eventFlags)" + (text.map { " " + Data($0.utf8).base64EncodedString() } ?? "")
            }
        }
    }

    /// Why the script can't control a machine.
    enum Unsupported: String, Equatable {
        /// Neither a Mac nor Linux.
        case system
        /// Linux without Python 3.
        case noPython = "no-python"
        /// Linux that won't let this account make a virtual mouse.
        case noUinput = "no-uinput"
    }

    enum Reply: Equatable {
        case ready(RemoteSystem)
        case untrusted
        case done
        case unsupported(Unsupported)
        case other

        init(_ line: String) {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(marker) else {
                self = .other
                return
            }
            let words = line.dropFirst(marker.count).split(separator: " ", maxSplits: 1).map(String.init)
            switch (words.first, words.count > 1 ? words[1] : nil) {
            case ("ready", let system?):
                self = RemoteSystem(rawValue: system).map(Reply.ready) ?? .other
            case ("untrusted", nil): self = .untrusted
            case ("done", nil): self = .done
            case ("unsupported", let reason?):
                self = Unsupported(rawValue: reason).map(Reply.unsupported) ?? .other
            default: self = .other
            }
        }
    }

    static let marker = "@unibrow-remote:"

    /// Commands go a line at a time, separated by `;` (base64 has none).
    static func line(for commands: [Command]) -> String {
        commands.map(\.wire).joined(separator: ";")
    }

    static var command: String {
        DirectTransferScripts.shellCommand(script)
    }

    /// A Mac runs `javaScript`, Linux `python`; anything else, or a Linux
    /// that can't run it, says why not.
    static let script = """
        case "$(uname)" in
        Darwin)
          exec /usr/bin/osascript -l JavaScript -e \(DirectTransferScripts.quote(javaScript)) ;;
        Linux)
          command -v python3 >/dev/null 2>&1 || { echo '\(marker)unsupported no-python'; exit 0; }
          [ -w /dev/uinput ] || { echo '\(marker)unsupported no-uinput'; exit 0; }
          exec python3 -I -u -c \(DirectTransferScripts.quote(python)) ;;
        *)
          echo '\(marker)unsupported system' ;;
        esac
        """

    /// Posts the events with CoreGraphics. Keeps its own idea of where the
    /// pointer is while moves come quickly, since the real position lags the
    /// events just posted; after a pause it reads it again, in case the Mac's
    /// own mouse moved it.
    ///
    /// While it runs, the pointer is drawn bigger, so it's easy to follow from
    /// across the room; it goes back to its size when the touchpad closes.
    /// The size it had is kept in a file until then, so a script that was cut
    /// off can't leave the bigger size passed off as the usual one. This uses
    /// WindowServer's own (private) call, as Accessibility's Pointer Size
    /// does; if it's ever gone, the pointer just stays as it is.
    static let javaScript = #"""
        ObjC.import("CoreGraphics");
        ObjC.import("AppKit");
        ObjC.import("ApplicationServices");
        ObjC.bindFunction("CGEventKeyboardSetUnicodeString", ["void", ["void *", "unsigned long", "void *"]]);

        var stdin = $.NSFileHandle.fileHandleWithStandardInput;
        var stdout = $.NSFileHandle.fileHandleWithStandardOutput;
        function say(word) {
          stdout.writeData($("\#(marker)" + word + "\n").dataUsingEncoding($.NSUTF8StringEncoding));
        }
        function post(event) { $.CGEventPost($.kCGHIDEventTap, event); }

        var screens = [], screensRead = 0;
        function readScreens() {
          var now = Date.now();
          if (now - screensRead < 3000) return;
          screensRead = now;
          var list = $.NSScreen.screens;
          if (list.count == 0) return;
          var primaryHeight = list.objectAtIndex(0).frame.size.height;
          screens = [];
          for (var i = 0; i < list.count; i++) {
            var f = list.objectAtIndex(i).frame;
            screens.push({ x: f.origin.x, y: primaryHeight - f.origin.y - f.size.height, w: f.size.width, h: f.size.height });
          }
        }
        function screenAt(p) {
          for (var i = 0; i < screens.length; i++) {
            var s = screens[i];
            if (p.x >= s.x && p.x < s.x + s.w && p.y >= s.y && p.y < s.y + s.h) return s;
          }
          return null;
        }
        function clamp(p, from) {
          readScreens();
          if (screens.length == 0 || screenAt(p)) return p;
          var s = screenAt(from) || screens[0];
          return { x: Math.min(Math.max(p.x, s.x), s.x + s.w - 1), y: Math.min(Math.max(p.y, s.y), s.y + s.h - 1) };
        }

        var pos = null, lastUse = 0, held = false;
        function here() {
          var now = Date.now();
          if (!pos || now - lastUse > 400) {
            var l = $.CGEventGetLocation($.CGEventCreate(null));
            pos = { x: l.x, y: l.y };
          }
          lastUse = now;
          return pos;
        }
        function mouse(type, button, clicks) {
          var event = $.CGEventCreateMouseEvent(null, type, pos, button);
          if (clicks) $.CGEventSetIntegerValueField(event, $.kCGMouseEventClickState, clicks);
          post(event);
        }
        function move(dx, dy) {
          var from = here();
          pos = clamp({ x: from.x + dx, y: from.y + dy }, from);
          mouse(held ? $.kCGEventLeftMouseDragged : $.kCGEventMouseMoved, $.kCGMouseButtonLeft, held ? 1 : 0);
        }
        function click(right, count) {
          here();
          var down = right ? $.kCGEventRightMouseDown : $.kCGEventLeftMouseDown;
          var up = right ? $.kCGEventRightMouseUp : $.kCGEventLeftMouseUp;
          var button = right ? $.kCGMouseButtonRight : $.kCGMouseButtonLeft;
          for (var n = 1; n <= count; n++) { mouse(down, button, n); mouse(up, button, n); }
        }
        function scroll(dx, dy) {
          here();
          post($.CGEventCreateScrollWheelEvent2(null, $.kCGScrollEventUnitPixel, 2, dy, dx, 0));
        }

        function decode(base64) {
          var data = $.NSData.alloc.initWithBase64EncodedStringOptions($(base64), 0);
          return $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding).js;
        }
        // Keys come from the HID system's state, as Chromium's own tests post
        // shortcuts into Chrome, so a modifier pressed first counts for the key
        // after it. A shortcut's character is left to the key (and the Mac's
        // keyboard layout), as a real keyboard's is; text is set only on plain
        // keys and on characters no key types.
        var keySource = $.CGEventSourceCreate($.kCGEventSourceStateHIDSystemState);
        function keyEvent(code, down, flags, text) {
          var event = $.CGEventCreateKeyboardEvent(keySource, code, down);
          $.CGEventSetFlags(event, flags);
          var shortcut = flags & (0x100000 | 0x40000 | 0x80000);
          if (text && (!shortcut || code == 0)) {
            var units = $(text).dataUsingEncoding($.NSUTF16LittleEndianStringEncoding);
            $.CGEventKeyboardSetUnicodeString(event, units.length / 2, units.bytes);
          }
          post(event);
        }
        var modifierKeys = [[0x100000, 55], [0x20000, 56], [0x80000, 58], [0x40000, 59]];
        function key(code, flags, text) {
          var down = 0;
          modifierKeys.forEach(function (m) {
            if (flags & m[0]) { down |= m[0]; keyEvent(m[1], true, down); }
          });
          keyEvent(code, true, flags, text);
          keyEvent(code, false, flags, text);
          modifierKeys.slice().reverse().forEach(function (m) {
            if (flags & m[0]) { down &= ~m[0]; keyEvent(m[1], false, down); }
          });
        }
        function type(text) {
          for (var ch of text) {
            keyEvent(0, true, 0, ch);
            keyEvent(0, false, 0, ch);
          }
        }

        function run(command) {
          var p = command.split(" ");
          switch (p[0]) {
            case "m": move(Number(p[1]), Number(p[2])); break;
            case "s": scroll(Number(p[1]), Number(p[2])); break;
            case "c": click(p[1] == "r", Number(p[2])); break;
            case "d": here(); held = true; mouse($.kCGEventLeftMouseDown, $.kCGMouseButtonLeft, 1); break;
            case "u": here(); held = false; mouse($.kCGEventLeftMouseUp, $.kCGMouseButtonLeft, 1); break;
            case "t": type(decode(p[1])); break;
            case "k": key(Number(p[1]), Number(p[2]), p[3] ? decode(p[3]) : null); break;
          }
        }

        var bigPointer = 2.5, usualPointer = null;
        var pointerFile = $.NSTemporaryDirectory().js + "unibrow-pointer-size";
        function setPointerScale(scale) { $.CGSSetCursorScale($.CGSMainConnectionID(), scale); }
        function enlargePointer() {
          try {
            ObjC.bindFunction("CGSMainConnectionID", ["int", []]);
            ObjC.bindFunction("CGSGetCursorScale", ["int", ["int", "float *"]]);
            ObjC.bindFunction("CGSSetCursorScale", ["int", ["int", "float"]]);
            var saved = $.NSString.stringWithContentsOfFileEncodingError($(pointerFile), $.NSUTF8StringEncoding, null);
            if (saved && !saved.isNil() && Number(saved.js) > 0) {
              usualPointer = Number(saved.js);
            } else {
              var scale = Ref("float");
              if ($.CGSGetCursorScale($.CGSMainConnectionID(), scale) != 0) return;
              usualPointer = scale[0];
              $(String(usualPointer)).writeToFileAtomicallyEncodingError($(pointerFile), true, $.NSUTF8StringEncoding, null);
            }
            if (usualPointer < bigPointer) setPointerScale(bigPointer);
          } catch (error) { usualPointer = null; }
        }
        function restorePointer() {
          if (usualPointer === null) return;
          try {
            setPointerScale(usualPointer);
            $.NSFileManager.defaultManager.removeItemAtPathError($(pointerFile), null);
          } catch (error) {}
        }

        if (!$.AXIsProcessTrusted()) say("untrusted");
        enlargePointer();
        say("ready mac");
        var pending = "";
        while (true) {
          var data = stdin.availableData;
          if (data.length == 0) break;
          pending += $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding).js;
          var end;
          while ((end = pending.indexOf("\n")) >= 0) {
            var line = pending.slice(0, end);
            pending = pending.slice(end + 1);
            line.split(";").forEach(function (command) {
              try { run(command); } catch (error) {}
            });
            say("done");
          }
        }
        if (held) mouse($.kCGEventLeftMouseUp, $.kCGMouseButtonLeft, 1);
        restorePointer();
        "";
        """#

    /// Makes a virtual mouse and keyboard with the kernel's uinput, and moves,
    /// clicks, scrolls and presses keys with it. Being a device of its own, it
    /// works under Wayland and X11 alike, in a desktop or a game's, and needs
    /// only Python 3 and write access to /dev/uinput: Steam's device rules
    /// (steam-devices, as on Bazzite and SteamOS) give it to whoever is
    /// logged in at the computer. The device goes when the script ends.
    ///
    /// Keys come as Mac key codes. One that types a character is pressed by
    /// that character, as a US keyboard types it; a character no key types
    /// there (é, emoji) can't be typed. Moves go through the desktop's pointer
    /// acceleration, as a real mouse's do.
    static let python = #"""
        import base64, fcntl, os, struct, sys, time

        def say(word):
            sys.stdout.write("\#(marker)" + word + "\n")
            sys.stdout.flush()

        EV_SYN, EV_KEY, EV_REL = 0, 1, 2
        REL_X, REL_Y, REL_HWHEEL, REL_WHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES = 0, 1, 6, 8, 11, 12
        BTN_LEFT, BTN_RIGHT = 0x110, 0x111
        # A wheel's notch is 120 of these; this many go to a point scrolled.
        SCROLL_UNITS = 2
        # Between presses, so a burst of keys arrives as a person's would.
        PAUSE = 0.004

        def open_device():
            fd = os.open("/dev/uinput", os.O_WRONLY)
            fcntl.ioctl(fd, 0x40045564, EV_KEY)  # UI_SET_EVBIT
            fcntl.ioctl(fd, 0x40045564, EV_REL)
            for code in list(range(1, 249)) + [BTN_LEFT, BTN_RIGHT]:
                fcntl.ioctl(fd, 0x40045565, code)  # UI_SET_KEYBIT
            for code in (REL_X, REL_Y, REL_HWHEEL, REL_WHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES):
                fcntl.ioctl(fd, 0x40045566, code)  # UI_SET_RELBIT
            # UI_DEV_SETUP: on the virtual bus, by a name it can be told by.
            fcntl.ioctl(fd, 0x405C5503, struct.pack("=4H80sI", 0x06, 0, 0, 1, b"Unibrow Touchpad", 0))
            fcntl.ioctl(fd, 0x5501)  # UI_DEV_CREATE
            # The desktop takes a moment to start reading a new device.
            time.sleep(0.5)
            return fd

        def send(events):
            os.write(fd, b"".join(struct.pack("llHHi", 0, 0, *e) for e in events + [(EV_SYN, 0, 0)]))

        def press(code, down):
            send([(EV_KEY, code, 1 if down else 0)])
            time.sleep(PAUSE)

        def move(dx, dy):
            send([(EV_REL, axis, value) for axis, value in ((REL_X, dx), (REL_Y, dy)) if value])

        wheel = {REL_HWHEEL: 0, REL_WHEEL: 0}
        def scroll(dx, dy):
            # Positive dy moves the content down, as a wheel turned up does;
            # positive dx moves it right, as a wheel turned left does.
            events = []
            for axis, fine, value in ((REL_HWHEEL, REL_HWHEEL_HI_RES, -dx), (REL_WHEEL, REL_WHEEL_HI_RES, dy)):
                if not value:
                    continue
                units = value * SCROLL_UNITS
                events.append((EV_REL, fine, units))
                # Whole notches too, for what reads only those.
                wheel[axis] += units
                notches = int(wheel[axis] / 120)
                if notches:
                    wheel[axis] -= notches * 120
                    events.append((EV_REL, axis, notches))
            if events:
                send(events)

        def click(right, count):
            button = BTN_RIGHT if right else BTN_LEFT
            for _ in range(count):
                press(button, True)
                press(button, False)

        held = False
        def hold(down):
            global held
            held = down
            press(BTN_LEFT, down)

        # Characters, by the key that types them on a US keyboard and whether
        # it takes shift.
        KEYS = {" ": (57, False)}
        for plain, shifted, first in (
            ("1234567890-=", "!@#$%^&*()_+", 2),
            ("qwertyuiop[]", "QWERTYUIOP{}", 16),
            ("asdfghjkl;'`", "ASDFGHJKL:\"~", 30),
            ("\\zxcvbnm,./", "|ZXCVBNM<>?", 43),
        ):
            for i in range(len(plain)):
                KEYS[plain[i]] = (first + i, False)
                KEYS[shifted[i]] = (first + i, True)
        # Mac key codes of the keys that type nothing: return, tab, space,
        # delete, escape, F11, home, page up, forward delete, end, page down,
        # and the arrows.
        SPECIAL = {
            36: 28, 48: 15, 49: 57, 51: 14, 53: 1, 103: 87, 115: 102, 116: 104,
            117: 111, 119: 107, 121: 109, 123: 105, 124: 106, 125: 108, 126: 103,
        }
        # The Mac's modifier flags: ⌘ is Super, ⌃ Ctrl, ⌥ Alt and ⇧ Shift.
        MODIFIERS = ((0x100000, 125), (0x40000, 29), (0x80000, 56), (0x20000, 42))

        def key(code, flags, text):
            if text:
                if text not in KEYS:
                    return
                code, shift = KEYS[text]
                if shift:
                    flags |= 0x20000
            elif code in SPECIAL:
                code = SPECIAL[code]
            else:
                return
            modifiers = [m for bit, m in MODIFIERS if flags & bit]
            for m in modifiers:
                press(m, True)
            press(code, True)
            press(code, False)
            for m in reversed(modifiers):
                press(m, False)

        def decode(text):
            return base64.b64decode(text).decode("utf-8", "replace")

        def run(command):
            p = command.split(" ")
            if p[0] == "m": move(int(p[1]), int(p[2]))
            elif p[0] == "s": scroll(int(p[1]), int(p[2]))
            elif p[0] == "c": click(p[1] == "r", int(p[2]))
            elif p[0] == "d": hold(True)
            elif p[0] == "u": hold(False)
            elif p[0] == "t":
                for ch in decode(p[1]):
                    key(0, 0, ch)
            elif p[0] == "k": key(int(p[1]), int(p[2]), decode(p[3]) if len(p) > 3 else None)

        fd = open_device()
        say("ready linux")
        try:
            for line in sys.stdin.buffer:
                for command in line.decode("utf-8", "replace").strip().split(";"):
                    try:
                        run(command)
                    except Exception:
                        pass
                say("done")
        finally:
            if held:
                press(BTN_LEFT, False)
        """#
}

/// Turns what the terminal view sends for a keystroke (text, or the bytes a
/// terminal uses for Return, Delete, arrows and control keys) into key
/// presses on the Mac.
nonisolated enum TerminalKeyTranslator {
    /// `modifiers` (the key bar's ⌃ ⌥ ⌘) apply to the first key only, as the
    /// terminal's do.
    static func commands(for bytes: [UInt8], modifiers: MacModifiers = []) -> [RemoteComputerScript.Command] {
        var commands: [RemoteComputerScript.Command] = []
        var text = ""
        var pending = modifiers

        func flushText() {
            if !text.isEmpty {
                commands.append(.type(text))
                text = ""
            }
        }
        func press(_ code: Int, _ extra: MacModifiers = [], text keyText: String? = nil) {
            flushText()
            commands.append(.key(code: code, modifiers: pending.union(extra), text: keyText))
            pending = []
        }
        func press(_ character: Character, _ extra: MacModifiers = []) {
            let (code, shift) = MacKeyCode.key(for: character) ?? (0, false)
            press(code, shift ? extra.union(.shift) : extra, text: String(character))
        }

        let scalars = Array(String(decoding: bytes, as: UTF8.self).unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            i += 1
            switch scalar.value {
            case 0x1B:
                guard i < scalars.count else {
                    press(MacKeyCode.escape)
                    continue
                }
                let next = scalars[i]
                if next == "[" || next == "O" {
                    // ESC [ params final: arrows, Home/End, Page Up/Down, Forward Delete.
                    var j = i + 1
                    var parameters = ""
                    while j < scalars.count, !(0x40...0x7E).contains(scalars[j].value) {
                        parameters.unicodeScalars.append(scalars[j])
                        j += 1
                    }
                    guard j < scalars.count else {
                        i = j
                        continue
                    }
                    let final = scalars[j]
                    i = j + 1
                    let fields = parameters.split(separator: ";").compactMap { Int($0) }
                    let extra = fields.count > 1 ? xtermModifiers(fields[1]) : []
                    if let code = csiKey(final: final, first: fields.first) {
                        press(code, extra)
                    }
                } else {
                    // ESC then a character: the terminal's alt, which is the Mac's option.
                    i += 1
                    press(Character(next), .option)
                }
            case 0x0D, 0x0A:
                press(MacKeyCode.returnKey)
            case 0x09:
                press(MacKeyCode.tab)
            case 0x7F, 0x08:
                press(MacKeyCode.delete)
            case 0x00:
                press(MacKeyCode.space, .control)
            case 0x01...0x1A:
                press(Character(UnicodeScalar(scalar.value + 0x60)!), .control)
            case 0x1C...0x1F:
                break
            default:
                if pending.isEmpty {
                    text.unicodeScalars.append(scalar)
                } else {
                    press(Character(scalar))
                }
            }
        }
        flushText()
        return commands
    }

    private static func csiKey(final: UnicodeScalar, first: Int?) -> Int? {
        switch final {
        case "A": MacKeyCode.up
        case "B": MacKeyCode.down
        case "C": MacKeyCode.right
        case "D": MacKeyCode.left
        case "H": MacKeyCode.home
        case "F": MacKeyCode.end
        case "~":
            switch first {
            case 1, 7: MacKeyCode.home
            case 4, 8: MacKeyCode.end
            case 3: MacKeyCode.forwardDelete
            case 5: MacKeyCode.pageUp
            case 6: MacKeyCode.pageDown
            default: nil
            }
        default: nil
        }
    }

    /// xterm's modifier parameter: 1 + shift(1) + alt(2) + ctrl(4) + meta(8).
    private static func xtermModifiers(_ value: Int) -> MacModifiers {
        let bits = value - 1
        var modifiers: MacModifiers = []
        if bits & 1 != 0 { modifiers.insert(.shift) }
        if bits & 2 != 0 { modifiers.insert(.option) }
        if bits & 4 != 0 { modifiers.insert(.control) }
        if bits & 8 != 0 { modifiers.insert(.command) }
        return modifiers
    }
}
