import Foundation
import Testing

/// The changes `LocalFileSystem` can make, which every download ends in.
@Suite nonisolated struct LocalFileSystemTests {
    let folder: TestFolder

    init() throws {
        folder = try TestFolder("local")
    }

    @Test func writesAFileInPieces() async throws {
        let fileSystem = folder.fileSystem
        let contents = TestFolder.bytes(300_000)

        let writer = try await fileSystem.openForWriting("/out.bin")
        try await writer.write(contents.prefix(100_000), at: 0)
        try await writer.write(contents.dropFirst(100_000), at: 100_000)
        try await writer.close()

        #expect(try folder.data("out.bin") == contents)
    }

    @Test func openingForWritingEmptiesWhatWasThere() async throws {
        try folder.write("out.txt", "something much longer than its replacement")
        let fileSystem = folder.fileSystem

        let writer = try await fileSystem.openForWriting("/out.txt")
        try await writer.write(Data("short".utf8), at: 0)
        try await writer.close()

        #expect(try folder.text("out.txt") == "short")
    }

    @Test func aFileWithNothingWrittenIsEmptyButThere() async throws {
        let fileSystem = folder.fileSystem

        let writer = try await fileSystem.openForWriting("/empty")
        try await writer.close()

        #expect(try folder.data("empty").isEmpty)
    }

    @Test func cantWriteIntoAFolderThatIsntThere() async throws {
        let fileSystem = folder.fileSystem

        await #expect(throws: (any Error).self) {
            _ = try await fileSystem.openForWriting("/Missing/out.txt")
        }
    }

    @Test func describesWhatIsAtAPath() async throws {
        try folder.write("a.txt", "12345")
        try folder.makeFolder("Sub")
        let fileSystem = folder.fileSystem

        let file = try #require(try await fileSystem.entry(at: "/a.txt"))
        #expect(file.name == "a.txt")
        #expect(file.path == "/a.txt")
        #expect(!file.isDirectory)
        #expect(file.size == 5)

        let sub = try #require(try await fileSystem.entry(at: "/Sub"))
        #expect(sub.isDirectory)

        #expect(try await fileSystem.entry(at: "/nope.txt") == nil)
        #expect(try await fileSystem.entry(at: "/Sub/nope/deeper.txt") == nil)
    }

    @Test func listsLinksAsWhatTheyPointAt() async throws {
        let elsewhere = try TestFolder("elsewhere")
        try elsewhere.write("target.txt", "1234567")
        try folder.write("plain.txt", "x")
        try folder.link("to-folder", to: elsewhere.url.path)
        try folder.link("to-file", to: elsewhere.url("target.txt").path)
        try folder.link("dangling", to: "/nowhere/at/all")
        #expect(mkfifo(folder.url("pipe").path, 0o644) == 0)

        let entries = try await folder.fileSystem.contentsOfDirectory(at: "/")
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

        #expect(byName["plain.txt"]?.isSymbolicLink == false)
        #expect(byName["plain.txt"]?.isSpecial == false)
        #expect(byName["to-folder"]?.isDirectory == true)
        #expect(byName["to-folder"]?.isSymbolicLink == true)
        #expect(byName["to-file"]?.isDirectory == false)
        #expect(byName["to-file"]?.isSymbolicLink == true)
        #expect(byName["to-file"]?.size == 7)
        #expect(byName["to-file"]?.isSpecial == false)
        #expect(byName["dangling"]?.isSymbolicLink == true)
        #expect(byName["dangling"]?.isSpecial == true)
        #expect(byName["pipe"]?.isSpecial == true)
        #expect(byName["pipe"]?.isDirectory == false)
    }

    @Test func removeFileNeverRemovesAFolder() async throws {
        try folder.write("Sub/a.txt", "a")
        let fileSystem = folder.fileSystem

        await #expect(throws: (any Error).self) {
            try await fileSystem.removeFile(at: "/Sub")
        }
        #expect(folder.exists("Sub/a.txt"))
    }

    @Test func removeFileRemovesALinkNotItsTarget() async throws {
        let elsewhere = try TestFolder("elsewhere")
        try elsewhere.write("target.txt", "keep")
        try folder.link("to-folder", to: elsewhere.url.path)
        try folder.link("to-file", to: elsewhere.url("target.txt").path)
        let fileSystem = folder.fileSystem

        try await fileSystem.removeFile(at: "/to-folder")
        try await fileSystem.removeFile(at: "/to-file")

        #expect(folder.tree().isEmpty)
        #expect(try elsewhere.text("target.txt") == "keep")
    }

    @Test func removeDirectoryOnlyRemovesAnEmptyFolder() async throws {
        try folder.write("Full/a.txt", "a")
        try folder.makeFolder("Empty")
        let fileSystem = folder.fileSystem

        await #expect(throws: (any Error).self) {
            try await fileSystem.removeDirectory(at: "/Full")
        }
        try await fileSystem.removeDirectory(at: "/Empty")

        #expect(folder.tree() == ["/Full", "/Full/a.txt"])
    }

    @Test func removingSomethingThatIsntThereSaysSo() async throws {
        let fileSystem = folder.fileSystem
        do {
            try await fileSystem.removeFile(at: "/nope.txt")
            Issue.record("expected an error")
        } catch {
            #expect(error.isFileNotFound)
        }
    }

    @Test func movingNeverReplaces() async throws {
        try folder.write("a.txt", "a")
        try folder.write("b.txt", "b")
        try folder.makeFolder("Sub")
        let fileSystem = folder.fileSystem

        await #expect(throws: (any Error).self) {
            try await fileSystem.moveItem(at: "/a.txt", to: "/b.txt")
        }
        #expect(try folder.text("a.txt") == "a")
        #expect(try folder.text("b.txt") == "b")

        try await fileSystem.moveItem(at: "/a.txt", to: "/Sub/renamed.txt")
        #expect(folder.tree() == ["/Sub", "/Sub/renamed.txt", "/b.txt"])
    }

    @Test func pathsCantClimbOutOfTheFolder() async throws {
        let outside = try TestFolder("outside")
        try outside.write("victim.txt", "outside")
        try outside.makeFolder("Root")
        let fileSystem = LocalFileSystem(rootURL: outside.url("Root"))

        // ".." is dropped, so this names "/victim.txt" inside Root, which isn't there.
        #expect(try await fileSystem.entry(at: "/../victim.txt") == nil)
        let writer = try await fileSystem.openForWriting("/../../planted.txt")
        try await writer.close()

        #expect(outside.tree() == ["/Root", "/Root/planted.txt", "/victim.txt"])
    }

    @Test func setsTheModificationDate() async throws {
        try folder.write("a.txt", "a")
        let fileSystem = folder.fileSystem
        let date = Date(timeIntervalSince1970: 1_600_000_000)

        try await fileSystem.setModificationDate(date, of: "/a.txt")

        #expect(try await fileSystem.entry(at: "/a.txt")?.modificationDate == date)
    }
}
