import Foundation
import Testing

/// The rules for what Quick Look is given: a file from a server must never be
/// opened as a web page, where it could run scripts or load things from the
/// internet.
@Suite nonisolated struct FilePreviewTests {
    @Test(arguments: [
        "page.html", "page.htm", "PAGE.HTML", "page.xhtml", "page.xht", "page.xhtm",
        "page.shtml", "drawing.svg", "drawing.svgz", "archive.tar.html",
    ])
    func webPagesAndDrawingsAreShownAsText(name: String) {
        #expect(FilePreview.kind(for: name) == .text)
    }

    @Test(arguments: ["report.pdf", "notes.txt", "data.json", "feed.xml", "letter.rtf", "sheet.xlsx", "song.mp3"])
    func documentsAreShownAsTheyAre(name: String) {
        #expect(FilePreview.kind(for: name) == .native)
    }

    @Test(arguments: ["README", "Makefile", ".bashrc", "app.conf-backup-1", "page.html.", "page.html "])
    func namesOfNoKnownTypeAreCheckedForText(name: String) {
        #expect(FilePreview.kind(for: name) == .sniff)
    }

    @Test(arguments: ["photos.zip", "photo.jpg", "film.mov", "saved.webarchive", "link.webloc"])
    func otherKnownTypesHaveNoKindOfTheirOwn(name: String) {
        #expect(FilePreview.kind(for: name) == nil)
    }

    @Test(arguments: [
        "saved.webarchive", "Saved.WebArchive", "link.webloc", "link.inetloc", "link.url", "link.fileloc",
        "link.afploc", "link.ftploc", "page.mht", "page.mhtml",
    ])
    func savedPagesAndLinkFilesWouldOpenAsWebPages(name: String) {
        #expect(FilePreview.opensAsWebPage(name))
    }

    @Test(arguments: ["photo.jpg", "film.mov", "photos.zip", "report.pdf", "notes.txt", "README", "webloc", ".url.txt"])
    func otherFilesWouldNot(name: String) {
        #expect(!FilePreview.opensAsWebPage(name))
    }

    @Test func tellsTextFromOtherBytes() {
        #expect(FilePreview.looksLikeText(Data()))
        #expect(FilePreview.looksLikeText(Data("plain words\n".utf8)))
        #expect(FilePreview.looksLikeText(Data("naïve café ☕️".utf8)))
        #expect(!FilePreview.looksLikeText(Data([0x68, 0x69, 0x00, 0x68, 0x69])))
        #expect(!FilePreview.looksLikeText(Data([0xFF, 0xFE, 0x68, 0x00])))
        #expect(!FilePreview.looksLikeText(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))

        // A character cut in half where the sample ends doesn't count against it.
        let cut = Data("café ☕️".utf8).dropLast(2)
        #expect(String(data: cut, encoding: .utf8) == nil)
        #expect(FilePreview.looksLikeText(cut))
    }

    @Test func namesForTheCopyAreSafe() {
        #expect(FilePreview.safeFileName("notes.txt", asText: false) == "notes.txt")
        #expect(FilePreview.safeFileName("page.html", asText: true) == "page.html.txt")
        #expect(FilePreview.safeFileName("../../etc/passwd", asText: false) == ".._.._etc_passwd")
        #expect(FilePreview.safeFileName("a:b", asText: false) == "a_b")
        #expect(FilePreview.safeFileName("", asText: false) == "File")
        #expect(FilePreview.safeFileName(".", asText: false) == "File")
        #expect(FilePreview.safeFileName("..", asText: true) == "File.txt")

        let long = String(repeating: "é", count: 200) + ".html"
        let safe = FilePreview.safeFileName(long, asText: true)
        #expect(safe.utf8.count <= 255)
        #expect(safe.hasSuffix(".html.txt"))
    }

    /// What the Mac does with a name: text for anything that would open as a
    /// page, however the name is dressed up.
    @Test(arguments: [
        "page.html", "page.xht", "drawing.svg", "saved.webarchive", "link.webloc", "link.url",
    ])
    func nothingThatOpensAsAPageKeepsItsName(name: String) {
        let asText = FilePreview.kind(for: name) == .text || FilePreview.opensAsWebPage(name)
        #expect(asText)
        #expect(FilePreview.safeFileName(name, asText: asText).hasSuffix(".txt"))
    }
}
