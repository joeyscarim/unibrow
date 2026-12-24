import Testing

/// YouTube's shortcuts, as the keys pressed on a Mac or a Linux computer.
@Suite
struct YouTubeShortcutsTests {
    private func shortcut(_ title: String) -> YouTubeShortcut {
        YouTubeShortcut.all.first { $0.title == title }!
    }

    @Test func lettersArePressedAsThemselves() {
        #expect(shortcut("Play or Pause").command(on: .mac) == .key(code: 40, modifiers: [], text: "k"))
        #expect(shortcut("Play or Pause").keyLabel == "K")
        #expect(shortcut("Full Screen").command(on: .mac) == .key(code: 3, modifiers: [], text: "f"))
    }

    @Test func backIsTheBrowsersCommandBracket() {
        #expect(shortcut("Back").command(on: .mac) == .key(code: 33, modifiers: .command, text: "["))
        #expect(shortcut("Back").keyLabel == "⌘[")
    }

    @Test func browserFullScreenIsControlCommandF() {
        #expect(shortcut("Browser Full Screen").command(on: .mac) == .key(code: 3, modifiers: [.control, .command], text: "f"))
        #expect(shortcut("Browser Full Screen").keyLabel == "⌃⌘F")
    }

    @Test func zoomIsCommandEqualsAndMinus() {
        #expect(shortcut("Zoom In").command(on: .mac) == .key(code: 24, modifiers: .command, text: "="))
        #expect(shortcut("Zoom Out").command(on: .mac) == .key(code: 27, modifiers: .command, text: "-"))
        #expect(shortcut("Zoom Out").keyLabel == "⌘-")
    }

    @Test func linuxBrowsersHaveTheirOwnKeys() {
        #expect(shortcut("Back").command(on: .linux) == .key(code: MacKeyCode.left, modifiers: .option, text: nil))
        #expect(shortcut("Browser Full Screen").command(on: .linux) == .key(code: MacKeyCode.f11, modifiers: [], text: nil))
        #expect(shortcut("Zoom In").command(on: .linux) == .key(code: 24, modifiers: .control, text: "="))
        #expect(shortcut("Zoom Out").command(on: .linux) == .key(code: 27, modifiers: .control, text: "-"))
    }

    @Test func youTubesOwnKeysAreTheSameOnLinux() {
        for shortcut in YouTubeShortcut.all where !["Back", "Browser Full Screen", "Zoom In", "Zoom Out"].contains(shortcut.title) {
            #expect(shortcut.command(on: .linux) == shortcut.command(on: .mac), "\(shortcut.title)")
        }
    }

    @Test func arrowsTypeNothing() {
        #expect(shortcut("Volume Up").command(on: .mac) == .key(code: MacKeyCode.up, modifiers: [], text: nil))
    }

    @Test func jumpsAreTheDigits() {
        #expect(YouTubeShortcut.jumps.map(\.jumpPercent) == [0, 20, 40, 60, 80])
        #expect(shortcut("Jump to Start").command(on: .mac) == .key(code: 29, modifiers: [], text: "0"))
        #expect(shortcut("Jump to 40%").command(on: .mac) == .key(code: 21, modifiers: [], text: "4"))
        #expect(shortcut("Play or Pause").jumpPercent == nil)
    }

    @Test func everyKeyIsKnownAndEveryTitleUnique() {
        let all = YouTubeShortcut.all
        #expect(Set(all.map(\.title)).count == all.count)
        for shortcut in all {
            if case .key(let code, _, let text?) = shortcut.command(on: .mac), text != "a" {
                #expect(code != 0, "\(shortcut.title) has no key")
            }
        }
    }
}
