import Foundation
import Testing

/// Deleting is for good, so these are mostly about what must be left alone.
@Suite nonisolated struct RemoteDeleteTests {
    let folder: TestFolder

    init() throws {
        folder = try TestFolder("delete")
    }

    @Test func deletesAFile() async throws {
        try folder.write("a.txt", "a")
        try folder.write("b.txt", "b")
        let fileSystem = folder.fileSystem

        try await RemoteDelete.delete(at: "/a.txt", on: fileSystem)

        #expect(folder.tree() == ["/b.txt"])
    }

    @Test func deletesAFolderAndEverythingInIt() async throws {
        try folder.write("Old/a.txt", "a")
        try folder.write("Old/.hidden", "h")
        try folder.write("Old/Deep/Deeper/b.txt", "b")
        try folder.makeFolder("Old/Empty")
        try folder.write("keep.txt", "keep")
        let fileSystem = folder.fileSystem
        let gone = Collected()

        try await RemoteDelete.delete(at: "/Old", on: fileSystem) { gone.add($0) }

        #expect(folder.tree() == ["/keep.txt"])
        #expect(gone.values.count == 7)
        // A folder goes after what's in it.
        #expect(gone.values.last == "/Old")
    }

    @Test func refusesTheTopFolder() async throws {
        try folder.write("a.txt", "a")
        let fileSystem = folder.fileSystem

        await #expect(throws: DeleteError.topFolder) {
            try await RemoteDelete.delete(at: "/", on: fileSystem)
        }
        #expect(folder.tree() == ["/a.txt"])
    }

    @Test func deletingALinkLeavesWhatItPointsAt() async throws {
        let elsewhere = try TestFolder("elsewhere")
        try elsewhere.write("precious.txt", "do not delete")
        try elsewhere.write("Sub/also.txt", "nor this")
        try folder.link("shortcut", to: elsewhere.url.path)
        let fileSystem = folder.fileSystem

        // Asked about on its own it looks like any folder; only the listing says it's a link.
        #expect(try await entry("/shortcut", on: fileSystem).isDirectory)
        try await RemoteDelete.delete(at: "/shortcut", on: fileSystem)

        #expect(folder.tree().isEmpty)
        #expect(elsewhere.tree() == ["/Sub", "/Sub/also.txt", "/precious.txt"])
    }

    @Test func deletingAFolderLeavesWhatLinksInsideItPointAt() async throws {
        let elsewhere = try TestFolder("elsewhere")
        try elsewhere.write("precious.txt", "do not delete")
        try folder.write("Project/code.swift", "code")
        try folder.link("Project/vendor", to: elsewhere.url.path)
        try folder.link("Project/file-link", to: elsewhere.url("precious.txt").path)
        try folder.link("Project/dangling", to: "/nowhere/at/all")
        let fileSystem = folder.fileSystem

        try await RemoteDelete.delete(at: "/Project", on: fileSystem)

        #expect(folder.tree().isEmpty)
        #expect(elsewhere.tree() == ["/precious.txt"])
        #expect(try elsewhere.text("precious.txt") == "do not delete")
    }

    @Test func deletesALinkToNothing() async throws {
        try folder.link("dangling", to: "/nowhere/at/all")
        try folder.write("keep.txt", "keep")
        let fileSystem = folder.fileSystem

        try await RemoteDelete.delete(at: "/dangling", on: fileSystem)

        #expect(folder.tree() == ["/keep.txt"])
    }

    @Test func deletesSeveralThingsInOneFolder() async throws {
        try folder.write("Inbox/a.txt", "a")
        try folder.write("Inbox/Sub/b.txt", "b")
        try folder.write("Inbox/keep.txt", "keep")
        let fileSystem = folder.fileSystem

        try await RemoteDelete.delete(["a.txt", "Sub"], in: "/Inbox", on: fileSystem)

        #expect(folder.tree() == ["/Inbox", "/Inbox/keep.txt"])
    }

    @Test func somethingAlreadyGoneIsPassedOver() async throws {
        try folder.write("a.txt", "a")
        try folder.write("b.txt", "b")
        try folder.write("keep.txt", "keep")
        let fileSystem = folder.fileSystem

        try await RemoteDelete.delete(["a.txt", "gone.txt", "b.txt"], in: "/", on: fileSystem)
        try await RemoteDelete.delete(at: "/never-was.txt", on: fileSystem)

        #expect(folder.tree() == ["/keep.txt"])
    }

    @Test func namesThatOnlyLookAlikeArentMixedUp() async throws {
        // "é" as one character, and as "e" with an accent added: the same to
        // the eye, and to Swift's ==, but two names to a server.
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        let listed = [RemoteFileEntry(name: composed, path: "/" + composed, isDirectory: false)]
        let lookalike = FaultyFileSystem(folder.fileSystem, faults: .init(extraEntries: ["/": listed]))

        // Only the composed one is listed, so asking for the other deletes nothing.
        try await RemoteDelete.delete([decomposed], in: "/", on: lookalike)

        #expect(lookalike.log.removed.isEmpty)
    }

    /// A share lists a link to a folder as a link and nothing more, and
    /// would delete the folder it leads to in place of the link.
    @Test func aLinkToAFolderOnAShareIsLeftAlone() async throws {
        try folder.write("Old/a.txt", "a")
        try folder.makeFolder("Old/to-folder")
        try folder.write("Old/to-file.txt", "a link to a file is still just deleted")
        let share = FaultyFileSystem(folder.fileSystem, faults: .init(
            listedAsLinks: ["/Old/to-folder", "/Old/to-file.txt"],
            changesGoThroughLinksToFolders: true
        ))

        await #expect(throws: LinkError.leadsToFolder("to-folder")) {
            try await RemoteDelete.delete(["to-file.txt", "to-folder", "a.txt"], in: "/Old", on: share)
        }

        #expect(share.log.removed == ["/Old/to-file.txt"])
        #expect(folder.tree() == ["/Old", "/Old/a.txt", "/Old/to-folder"])

        // Inside a folder being deleted, too: it stops there.
        await #expect(throws: LinkError.leadsToFolder("to-folder")) {
            try await RemoteDelete.delete(at: "/Old", on: share)
        }
        #expect(folder.exists("Old/to-folder"))
    }

    @Test func aNameThatWouldReachOutsideTheFolderDeletesNothing() async throws {
        try folder.write("Inbox/a.txt", "a")
        try folder.write("victim.txt", "outside the folder")
        let fileSystem = folder.fileSystem

        await #expect(throws: DeleteError.unsafeName("../victim.txt")) {
            try await RemoteDelete.delete(["a.txt", "../victim.txt"], in: "/Inbox", on: fileSystem)
        }

        #expect(folder.tree() == ["/Inbox", "/Inbox/a.txt", "/victim.txt"])
    }

    @Test func stopsAtTheFirstThingItCantDelete() async throws {
        try folder.write("Old/a.txt", "a")
        try folder.write("Old/b.txt", "b")
        try folder.write("Old/c.txt", "c")
        let stubborn = FaultyFileSystem(folder.fileSystem, faults: .init(failRemoveOf: "/Old/b.txt"))

        await #expect(throws: FaultyFileSystem.Failure.self) {
            try await RemoteDelete.delete(at: "/Old", on: stubborn)
        }

        #expect(folder.exists("Old/b.txt"))
        #expect(folder.exists("Old"))
    }

    @Test func aNameAServerShouldntSendStopsTheDelete() async throws {
        let outside = try TestFolder("outside")
        try outside.write("victim.txt", "outside the folder being deleted")
        try outside.write("Share/Old/a.txt", "a")
        let share = LocalFileSystem(rootURL: outside.url("Share"))
        let hostile = FaultyFileSystem(share, faults: .init(extraEntries: [
            "/Old": [RemoteFileEntry(name: "../../victim.txt", path: "/victim.txt", isDirectory: false)],
        ]))

        await #expect(throws: DeleteError.unsafeName("../../victim.txt")) {
            try await RemoteDelete.delete(at: "/Old", on: hostile)
        }

        #expect(outside.exists("victim.txt"))
    }

    @Test func aPathAServerMakesUpIsIgnoredInFavourOfTheName() async throws {
        let outside = try TestFolder("outside")
        try outside.write("Share/victim.txt", "in the share, but not in the folder being deleted")
        try outside.write("Share/Old/a.txt", "a")
        let share = LocalFileSystem(rootURL: outside.url("Share"))
        // Claims a file in /Old lives at /victim.txt.
        let hostile = FaultyFileSystem(share, faults: .init(extraEntries: [
            "/Old": [RemoteFileEntry(name: "ghost.txt", path: "/victim.txt", isDirectory: false)],
        ]))

        // The made-up entry isn't really in /Old, so deleting it fails there;
        // the point is that /victim.txt is never touched.
        _ = try? await RemoteDelete.delete(at: "/Old", on: hostile)

        #expect(outside.exists("Share/victim.txt"))
        #expect(!hostile.log.removed.contains("/victim.txt"))
    }

    @Test func cancellingStopsBetweenFiles() async throws {
        for number in 0..<200 {
            try folder.write("Old/\(number).txt", "x")
        }
        let fileSystem = folder.fileSystem

        let task = Task { try await RemoteDelete.delete(at: "/Old", on: fileSystem) }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(folder.exists("Old"))
    }
}

/// Collects values from a callback that may run on any thread.
nonisolated final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func add(_ value: String) {
        lock.withLock { stored.append(value) }
    }

    var values: [String] {
        lock.withLock { stored }
    }
}
