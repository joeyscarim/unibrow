import Foundation
import Testing

@Suite nonisolated struct PathAndNameTests {
    @Test func joinsPaths() {
        #expect(RemotePath.join("/", "a.txt") == "/a.txt")
        #expect(RemotePath.join("/Movies", "a.mkv") == "/Movies/a.mkv")
        #expect(RemotePath.join("/Movies/", "a.mkv") == "/Movies/a.mkv")
    }

    @Test func findsParentsAndNames() {
        #expect(RemotePath.parent(of: "/Movies/a.mkv") == "/Movies")
        #expect(RemotePath.parent(of: "/Movies") == "/")
        #expect(RemotePath.parent(of: "/Movies/") == "/")
        #expect(RemotePath.parent(of: "/") == "/")
        #expect(RemotePath.name(of: "/Movies/a.mkv") == "a.mkv")
        #expect(RemotePath.name(of: "/Movies/") == "Movies")
        #expect(RemotePath.name(of: "/") == "")
        #expect(RemotePath.name(of: "a.mkv") == "a.mkv")
    }

    @Test func tellsWhatIsInsideAFolder() {
        #expect(RemotePath.isInside("/a/b", folder: "/a"))
        #expect(RemotePath.isInside("/a", folder: "/a"))
        #expect(RemotePath.isInside("/a/b", folder: "/"))
        #expect(!RemotePath.isInside("/ab", folder: "/a"))
        #expect(!RemotePath.isInside("/a", folder: "/a/b"))
    }

    @Test func knowsWhichNamesAreSafe() {
        #expect(RemotePath.isSafeName("photo.jpg"))
        #expect(RemotePath.isSafeName(".hidden"))
        #expect(RemotePath.isSafeName("..."))
        #expect(!RemotePath.isSafeName(""))
        #expect(!RemotePath.isSafeName("."))
        #expect(!RemotePath.isSafeName(".."))
        #expect(!RemotePath.isSafeName("a/b"))
        #expect(!RemotePath.isSafeName("../a"))
        #expect(!RemotePath.isSafeName("a\u{0}b"))
    }

    @Test func namesUnfinishedFiles() {
        #expect(PartialFile.name(for: "photo.jpg") == ".photo.jpg.unibrow-partial")
        #expect(PartialFile.isPartialName(".photo.jpg.unibrow-partial"))
        #expect(!PartialFile.isPartialName("photo.jpg"))
        #expect(!PartialFile.isPartialName("photo.unibrow-partial"))

        // Never "._name", which servers set up for Macs hide or refuse.
        #expect(PartialFile.name(for: "_DSC0001.jpg") == ".~_DSC0001.jpg.unibrow-partial")
        #expect(PartialFile.isPartialName(PartialFile.name(for: "__init__.py")))
        for name in ["_", "_a", "__init__.py", "a", ".hidden", "._already"] {
            #expect(!PartialFile.name(for: name).hasPrefix("._"), "\(name)")
        }

        // A name near the 255-byte limit still gets a usable temporary name.
        let long = String(repeating: "é", count: 120) + ".jpg"
        let partial = PartialFile.name(for: long)
        #expect(partial.utf8.count <= 255)
        #expect(PartialFile.isPartialName(partial))
        #expect(partial == PartialFile.name(for: long))
        #expect(partial != PartialFile.name(for: long + "x"))
    }

    @Test func numbersCopies() {
        #expect(FileNames.numbered("photo.jpg", 2, isFolder: false) == "photo 2.jpg")
        #expect(FileNames.numbered("archive.tar.gz", 3, isFolder: false) == "archive.tar 3.gz")
        #expect(FileNames.numbered("README", 2, isFolder: false) == "README 2")
        #expect(FileNames.numbered(".bashrc", 2, isFolder: false) == ".bashrc 2")
        #expect(FileNames.numbered("Photos.2024", 2, isFolder: true) == "Photos.2024 2")
    }

    @Test func findsTheFirstFreeName() async {
        let taken: Set<String> = ["photo.jpg", "photo 2.jpg", "photo 3.jpg"]
        #expect(await FileNames.available(for: "photo.jpg", isFolder: false) { taken.contains($0) } == "photo 4.jpg")
        #expect(await FileNames.available(for: "new.jpg", isFolder: false) { taken.contains($0) } == "new.jpg")
    }

    @Test func pieceSizeGrowsWhenQuickAndShrinksWhenSlow() {
        var sizer = PieceSizer()
        let start = sizer.size
        sizer.record(elapsed: .milliseconds(100))
        #expect(sizer.size == start * 2)
        for _ in 0..<20 { sizer.record(elapsed: .milliseconds(1)) }
        #expect(sizer.size == PieceSizer.largest)
        sizer.record(elapsed: .seconds(1))
        #expect(sizer.size == PieceSizer.largest)
        for _ in 0..<20 { sizer.record(elapsed: .seconds(10)) }
        #expect(sizer.size == PieceSizer.smallest)
    }

    @Test func describesErrorsInWords() {
        #expect(FileErrorMessage.describe(POSIXError(.ENOENT)) == "It isn't there any more.")
        #expect(FileErrorMessage.describe(POSIXError(.EACCES)) == "You don't have permission to do that.")
        #expect(FileErrorMessage.describe(CopyError.alreadyExists("a.txt")) == "“a.txt” is already there.")
        #expect(FileErrorMessage.describe(CancellationError()) == "Cancelled.")
        #expect(POSIXError(.ENOENT).isFileNotFound)
        #expect(!POSIXError(.EACCES).isFileNotFound)
        #expect(CancellationError().endsTransfer)
        #expect(RemoteFileSystemError.closed.endsTransfer)
        #expect(POSIXError(.ECONNRESET).endsTransfer)
        #expect(!POSIXError(.EACCES).endsTransfer)
        #expect(!CopyError.alreadyExists("a").endsTransfer)
    }
}
