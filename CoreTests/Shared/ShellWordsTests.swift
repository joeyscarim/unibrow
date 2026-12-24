import Testing

/// How a menu bar item's arguments are split before its script gets them.
@Suite
struct ShellWordsTests {
    @Test func spacesSeparateWords() {
        #expect(ShellWords.split("on") == ["on"])
        #expect(ShellWords.split("  -a   disablesleep 1 ") == ["-a", "disablesleep", "1"])
        #expect(ShellWords.split("") == [])
        #expect(ShellWords.split("   ") == [])
    }

    @Test func quotesKeepSpacesInOneWord() {
        #expect(ShellWords.split("say 'hello there' \"and you\"") == ["say", "hello there", "and you"])
        #expect(ShellWords.split("a'b c'd") == ["ab cd"])
        // An empty pair is still a word.
        #expect(ShellWords.split("x '' y") == ["x", "", "y"])
    }

    @Test func backslashesKeepTheNextCharacter() {
        #expect(ShellWords.split("two\\ words") == ["two words"])
        #expect(ShellWords.split("\"say \\\"hi\\\"\"") == ["say \"hi\""])
        // Inside single quotes a backslash is just a backslash.
        #expect(ShellWords.split("'a\\b'") == ["a\\b"])
    }

    @Test func nothingIsExpanded() {
        #expect(ShellWords.split("$HOME * ~") == ["$HOME", "*", "~"])
    }

    @Test func anUnclosedQuoteRunsToTheEnd() {
        #expect(ShellWords.split("'open ended") == ["open ended"])
    }
}
