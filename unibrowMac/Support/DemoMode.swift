#if DEBUG
import AppKit
import Combine
import Foundation
import SwiftUI

/// Launch switches for debug builds.
///
/// - `-UnibrowDemo YES` lists made-up machines whose files are folders in the
///   app's temporary space, so everything can be tried without a server.
/// - `-UnibrowCheck <folder>` does that and then works the windows itself:
///   browsing, transfers, renaming, deleting and so on, checking what
///   happened each time. It prints a report, saves it with a picture of each
///   step in the folder (when the app may write there), and quits. The
///   windows stay invisible while it runs.
/// - `-UnibrowEditor <app>`, with the check: opens a file in that app and
///   waits for its saves to reach the "server".
/// - `-UnibrowEditorExtension <ext>`, with the check: the same, but opens a
///   file with that extension in whichever app the Mac uses for it.
/// - `-UnibrowCheckSystem YES`, with the check: also tries the Downloads
///   folder and the Keychain, with a file and an item made for the purpose
///   and removed again.
///
/// Files the app is launched with (`open -a Unibrow.app file…`) are uploaded
/// by the check, and a folder among them is downloaded into. The Mac lets a
/// sandboxed app into those and nothing around them, which is also what it
/// does for files picked in a panel or dropped from Finder.
@MainActor
enum DemoMode {
    /// The files and folders the app was launched with.
    static var handedFiles: [URL] = []

    static var checkFolder: URL? {
        UserDefaults.standard.string(forKey: "UnibrowCheck").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static var isAsked: Bool {
        UserDefaults.standard.bool(forKey: "UnibrowDemo") || checkFolder != nil
    }

    static func startIfAsked() {
        guard let folder = checkFolder else { return }
        let check = WindowCheck(output: folder)
        Task { await check.run() }
    }
}

/// Works the app's windows through what a person does with them, against the
/// demo machines, and checks the result each time.
@MainActor
final class WindowCheck {
    private let output: URL
    private let app = AppModel.shared
    private var canSavePictures = false
    /// Where the check keeps the files it downloads and uploads.
    private var work: URL
    private var lines: [String] = []
    private var failures = 0
    private var pictures = 0
    private var hider: Timer?
    private var cleanups: [() -> Void] = []

    init(output: URL) {
        self.output = output
        work = output
    }

    func run() async {
        hideWindows()
        hider = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideWindows() }
        }
        // Whatever goes wrong, don't sit there for ever.
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled, let self else { return }
            self.check("the check finished in time", false)
            self.finish()
        }
        await steps()
        watchdog.cancel()
        finish()
    }

    private func steps() async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        canSavePictures = FileManager.default.isWritableFile(atPath: output.path)
        let base = canSavePictures ? output : TemporaryFiles.root.appendingPathComponent("Check", isDirectory: true)
        work = base.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        note("Unibrow window check")
        note("version: \(AppVersion.display)")
        note("sandboxed: \(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)")
        note("temporary space: \(FileManager.default.temporaryDirectory.path)")
        note("pictures: \(canSavePictures ? output.path : "not saved, \(output.path) can't be written to")")

        guard let demo = app.demo else { return check("the demo machines were made", false) }
        guard await wait(until: { self.browser != nil }), let model = browser else {
            return check("a browser window opened", false)
        }
        check("a browser window opened", true)

        let hiddenBefore = model.showsHiddenFiles
        model.showsHiddenFiles = false
        cleanups.append { model.showsHiddenFiles = hiddenBefore }

        await settle(700)
        picture("start")
        await browsing(model, demo)
        await transfers(model, demo)
        await changes(model, demo)
        await handedFiles(model, demo)
        await opening(model, demo)
        await sheets(model, demo)
        await sidebar(model)
        await otherWindows()
        await icons()
        if UserDefaults.standard.bool(forKey: "UnibrowCheckSystem") { systemAccess() }
    }

    // MARK: - Steps

    private func browsing(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0]
        model.sidebarSelection = .place(machineID: nas.id, placeID: nas.placeID(of: nas.places[0]))
        let opened = await wait(until: { model.phase == .loaded && model.location?.path == "/" })
        check("choosing a share in the sidebar lists it", opened, "\(model.phase)")
        check(
            "folders come first and hidden files are left out",
            model.entries.map(\.name) == ["Backups", "Movies", "Music", "Photos", "Read me.txt"], names(model)
        )
        check(
            "the window is named for the share and the machine",
            model.title == "Media" && model.subtitle.contains("Attic NAS"), "\(model.title) / \(model.subtitle)"
        )
        await settle()
        picture("share")

        model.showsHiddenFiles = true
        check("Show Hidden Files shows them", model.entries.contains { $0.name == ".sync-state" }, names(model))
        model.showsHiddenFiles = false

        model.filter = "mo"
        check("the filter narrows the list", model.entries.map(\.name) == ["Movies"], names(model))
        model.filter = ""

        guard let movies = entry("Movies", model) else { return check("Movies is listed", false) }
        model.open(movies)
        let inside = await wait(until: { model.phase == .loaded && model.location?.path == "/Movies" })
        check("opening a folder goes into it", inside, model.location?.path ?? "nowhere")
        model.sort = FileSort(key: .size, ascending: false)
        check("sorting by size puts the biggest first", model.entries.first?.name == "Tears of Steel.mov", names(model))
        await settle()
        picture("folder")
        model.sort = FileSort()

        model.goUp()
        let up = await wait(until: { model.location?.path == "/" && !model.isListing })
        check("Enclosing Folder goes up", up)
        model.goBack()
        let back = await wait(until: { model.location?.path == "/Movies" && !model.isListing })
        check("Back returns to the folder", back)
        model.goForward()
        let forward = await wait(until: { model.location?.path == "/" && !model.isListing })
        check("Forward goes on again", forward)

        model.goInto("/Photos")
        _ = await wait(until: { model.location?.path == "/Photos" && !model.isListing })
        let wasFavorite = model.isFavorite
        model.toggleFavorite()
        check("the star makes the folder a favorite", model.isFavorite != wasFavorite)
        await settle()
        picture("favorite")
        model.toggleFavorite()
        check("and takes it away again", model.isFavorite == wasFavorite)

        let web = demo.machines[1]
        model.sidebarSelection = .place(machineID: web.id, placeID: web.placeID(of: web.places[0]))
        let sftp = await wait(until: { model.phase == .loaded && model.location?.path == "/var/www" })
        check("an SFTP place opens in its start folder", sftp, model.location?.path ?? "nowhere")
        check("the path bar shows each folder on the way", model.pathParts.map(\.name) == ["/", "var", "www"])
        await settle()
        picture("sftp")

        model.sidebarSelection = .place(machineID: nas.id, placeID: nas.placeID(of: nas.places[0]))
        _ = await wait(until: { model.phase == .loaded && model.location?.path == "/" && model.session?.isShare == true })
    }

    private func transfers(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0]
        guard let server = demo.folder(for: nas.places[0], on: nas) else { return check("the share has a folder", false) }
        let downloads = work.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

        await go("/Photos", model)
        let chosen = model.entries.filter { ["IMG_2041.png", "IMG_2042.png", "Trip notes.txt"].contains($0.name) }
        model.selection = chosen
        await settle()
        picture("selection")
        model.download(chosen, to: downloads)
        app.windowRequests.send(.transfers)
        let done = await wait(30, until: { self.isIdle })
        check("downloads finish", done && chosen.count == 3 && app.queue.jobs.allSatisfy { $0.state == .finished }, states)
        check(
            "the downloaded files match the server's",
            chosen.allSatisfy { same(downloads.appendingPathComponent($0.name), server.appendingPathComponent("Photos/\($0.name)")) }
        )
        await settle(700)
        picture("downloaded")

        model.download(chosen.filter { $0.name == "Trip notes.txt" }, to: downloads)
        _ = await wait(30, until: { self.isIdle })
        check(
            "downloading the same file again numbers it rather than replacing",
            exists(downloads.appendingPathComponent("Trip notes 2.txt")), listing(downloads).joined(separator: ", ")
        )

        await go("/", model)
        if let music = entry("Music", model) {
            model.download([music], to: downloads)
            _ = await wait(30, until: { self.isIdle })
            check(
                "a folder downloads with everything in it",
                listing(downloads.appendingPathComponent("Music")) == listing(server.appendingPathComponent("Music")),
                listing(downloads.appendingPathComponent("Music")).joined(separator: ", ")
            )
        }

        await go("/Backups", model)
        if let big = entry("laptop-2026-11.dmg", model) {
            model.download([big], to: downloads)
            let job = app.queue.jobs.last
            let moving = await wait(30, until: { (job?.progress.bytesDone ?? 0) > 0 || job?.state.isOver == true })
            picture("transferring")
            check("a big download shows how far it's got", moving, states)
            if let job, job.state == .running {
                app.queue.cancel(job)
                _ = await wait(30, until: { job.state.isOver })
                check("stopping it ends as cancelled", job.state == .cancelled, "\(job.state)")
                let leftovers = listing(downloads).filter { $0.contains("laptop") || $0.contains("unibrow-partial") }
                check("and leaves nothing half-written", leftovers.isEmpty, leftovers.joined(separator: ", "))
                await settle(600)
                picture("stopped")
            } else {
                note("     (the big download finished before it could be stopped)")
                try? FileManager.default.removeItem(at: downloads.appendingPathComponent(big.name))
            }
        }

        // Uploads.
        let outbox = work.appendingPathComponent("Outbox", isDirectory: true)
        let hello = outbox.appendingPathComponent("hello.txt")
        let album = outbox.appendingPathComponent("Album", isDirectory: true)
        try? FileManager.default.createDirectory(at: album.appendingPathComponent("deep"), withIntermediateDirectories: true)
        try? Data("first version\n".utf8).write(to: hello)
        try? Data("one\n".utf8).write(to: album.appendingPathComponent("one.txt"))
        try? Data(repeating: 7, count: 300_000).write(to: album.appendingPathComponent("deep/two.bin"))

        let folder = "/Photos/To sort"
        let onServer = server.appendingPathComponent("Photos/To sort")
        await go(folder, model)
        model.upload([hello, album], into: folder)
        let uploaded = await wait(30, until: { self.isIdle && Set(model.entries.map(\.name)) == ["Album", "hello.txt"] })
        check("uploads finish, and the folder reloads to show them", uploaded, "\(names(model)) — \(states)")
        check(
            "the uploaded files match",
            same(onServer.appendingPathComponent("hello.txt"), hello)
                && listing(onServer.appendingPathComponent("Album")) == listing(album),
            listing(onServer).joined(separator: ", ")
        )
        await settle()
        picture("uploaded")

        model.upload([hello], into: folder)
        let asked = await wait(until: { model.window?.attachedSheet != nil })
        await settle(500)
        picture("name-taken")
        check("uploading a name that's taken asks first", asked)
        let keptBoth = await press("Keep Both", model)
        let second = await wait(30, until: { self.isIdle && model.entries.contains { $0.name == "hello 2.txt" } })
        check("Keep Both uploads it under a new name", keptBoth && second, names(model))

        try? Data("second version\n".utf8).write(to: hello)
        model.upload([hello], into: folder)
        let replaced = await press("Replace", model)
        _ = await wait(30, until: { self.isIdle && self.text(onServer.appendingPathComponent("hello.txt")) == "second version\n" })
        check(
            "Replace puts the new file in the old one's place",
            replaced && text(onServer.appendingPathComponent("hello.txt")) == "second version\n",
            text(onServer.appendingPathComponent("hello.txt"))
        )

        let jobsBefore = app.queue.jobs.count
        model.upload([hello], into: folder)
        let skipped = await press("Skip", model)
        await settle(300)
        check("Skip uploads nothing", skipped && app.queue.jobs.count == jobsBefore)
        await settle(500)
        picture("transfers")
    }

    private func changes(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0]
        guard let server = demo.folder(for: nas.places[0], on: nas) else { return }
        let onServer = server.appendingPathComponent("Photos/To sort")
        await go("/Photos/To sort", model)

        model.makeFolder(named: "Keep")
        let made = await wait(until: { model.entries.contains { $0.name == "Keep" } })
        check("New Folder makes one", made && exists(onServer.appendingPathComponent("Keep")), names(model))

        model.makeFolder(named: "Keep")
        let refused = await wait(until: { model.notice != nil })
        check("a second folder with the same name is refused", refused, model.notice?.message ?? "nothing was said")
        await settle(600)
        picture("refused")
        model.notice = nil
        await settle(500)

        if let second = entry("hello 2.txt", model) {
            model.rename(second, to: "renamed.txt")
            let renamed = await wait(until: { model.entries.contains { $0.name == "renamed.txt" } })
            check(
                "renaming changes the name on the server",
                renamed && exists(onServer.appendingPathComponent("renamed.txt")) && !exists(onServer.appendingPathComponent("hello 2.txt")),
                names(model)
            )
        } else {
            check("hello 2.txt is listed", false, names(model))
        }

        if let renamed = entry("renamed.txt", model) {
            model.rename(renamed, to: "hello.txt")
            let refusedRename = await wait(until: { model.notice != nil })
            check(
                "renaming onto a name that's taken is refused, and both files are untouched",
                refusedRename && exists(onServer.appendingPathComponent("renamed.txt"))
                    && text(onServer.appendingPathComponent("hello.txt")) == "second version\n",
                model.notice?.message ?? "nothing was said"
            )
            model.notice = nil
            await settle(500)

            model.move([renamed], into: "/Photos/To sort/Keep")
            let moved = await wait(until: { !model.entries.contains { $0.name == "renamed.txt" } && !model.isListing })
            check("moving into a folder moves it on the server", moved && exists(onServer.appendingPathComponent("Keep/renamed.txt")), names(model))
        }

        model.selection = model.entries.filter { ["Album", "hello.txt"].contains($0.name) }
        model.deleteSelection()
        let asked = await wait(until: { model.window?.attachedSheet != nil })
        await settle(500)
        picture("delete")
        let cancelled = await press("Cancel", model)
        await settle(400)
        check(
            "Delete asks first, and Cancel leaves everything",
            asked && cancelled && exists(onServer.appendingPathComponent("Album/deep/two.bin")) && exists(onServer.appendingPathComponent("hello.txt"))
        )

        model.deleteSelection()
        let confirmed = await press("Delete", model)
        let gone = await wait(20, until: { model.entries.map(\.name) == ["Keep"] && !model.isListing })
        check(
            "Delete removes the file, and the folder with everything in it",
            confirmed && gone && !exists(onServer.appendingPathComponent("Album")) && !exists(onServer.appendingPathComponent("hello.txt")),
            names(model)
        )
        check(
            "and nothing else",
            exists(onServer.appendingPathComponent("Keep/renamed.txt")) && exists(server.appendingPathComponent("Photos/IMG_2041.png"))
                && listing(server.appendingPathComponent("Movies")).count == 4
        )
    }

    /// Files from outside the app's own space, which it can only read
    /// because the Mac handed them over.
    private func handedFiles(_ model: BrowserModel, _ demo: DemoContent) async {
        let handed = DemoMode.handedFiles
        guard !handed.isEmpty else {
            return note("     (launched with no files, so uploading from outside the app's own space wasn't tried)")
        }
        let nas = demo.machines[0]
        guard let server = demo.folder(for: nas.places[0], on: nas) else { return }
        note("handed over: \(handed.map(\.lastPathComponent).joined(separator: ", "))")

        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil {
            let closed = handed.allSatisfy { url in
                (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) == nil
            }
            check("the folder those are in is closed to the app, as the sandbox means it to be", closed)
        }

        let folder = "/Photos/To sort"
        let onServer = server.appendingPathComponent("Photos/To sort")
        await go(folder, model)
        model.upload(handed, into: folder)
        let wanted = Set(handed.map(\.lastPathComponent))
        let uploaded = await wait(30, until: { self.isIdle && wanted.isSubset(of: Set(model.entries.map(\.name))) })
        let whole = handed.allSatisfy { sameTree(onServer.appendingPathComponent($0.lastPathComponent), $0) }
        check("files and folders handed to the app upload whole", uploaded && whole, "\(names(model)) — \(states)")

        // Download To… puts files in a folder picked the same way.
        guard let target = handed.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }) else { return }
        await go("/Photos", model)
        guard let notes = entry("Trip notes.txt", model) else { return check("Trip notes.txt is listed", false, names(model)) }
        model.download([notes], to: target)
        _ = await wait(30, until: { self.isIdle })
        check(
            "a download into a folder handed to the app arrives whole",
            same(target.appendingPathComponent(notes.name), server.appendingPathComponent("Photos/\(notes.name)")),
            states
        )
    }

    /// The icon picker: each choice lands on the app's own Dock tile, and the
    /// plug-in that keeps it there while the app is closed is in the app with
    /// the same pictures. What the Dock then draws can't be seen from here.
    private func icons() async {
        let dockIcon = app.dockIcon
        let before = dockIcon.icon

        var problems: [String] = []
        var worn: [(icon: MacAppIcon, tile: [UInt8])] = []
        for icon in MacAppIcon.allCases {
            dockIcon.icon = icon
            await settle(250)
            let tile = NSApp.applicationIconImage.flatMap(small) ?? []
            if let picture = icon.image(in: .main) {
                if !looksTheSame(tile, small(picture) ?? []) { problems.append("\(icon.name) isn't on the tile") }
            } else if icon != .standard {
                problems.append("no picture of \(icon.name)")
            }
            for other in worn where looksTheSame(other.tile, tile) {
                problems.append("\(icon.name) looks like \(other.icon.name) on the tile")
            }
            worn.append((icon, tile))
            let saved = UserDefaults.standard.string(forKey: "macAppIcon")
            if saved != (icon == .standard ? nil : icon.rawValue) { problems.append("\(icon.name) saved as \(saved ?? "nothing")") }
        }
        check("each icon in Settings lands on the Dock tile and is remembered", problems.isEmpty, problems.joined(separator: "; "))

        let name = Bundle.main.object(forInfoDictionaryKey: "NSDockTilePlugIn") as? String
        let plugIn = name.flatMap { Bundle.main.builtInPlugInsURL?.appendingPathComponent($0) }.flatMap(Bundle.init(url:))
        let hasPictures = MacAppIcon.allCases.allSatisfy { icon in
            icon == .standard || icon.image(in: .main)?.tiffRepresentation == plugIn.flatMap { icon.image(in: $0) }?.tiffRepresentation
        }
        check(
            "the plug-in that keeps the icon in the Dock is in the app, with the same pictures",
            plugIn?.object(forInfoDictionaryKey: "NSPrincipalClass") as? String == "UnibrowDockTilePlugIn" && hasPictures,
            name ?? "the app doesn't name one"
        )

        // A picture of the picker, which is one tab of Settings, with an
        // icon chosen that isn't the first.
        if canSavePictures {
            dockIcon.icon = .cyclops
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 540, height: 380),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.title = "App Icon"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: AppIconSettings().environmentObject(dockIcon))
            window.orderFront(nil)
            await settle(600)
            picture("app-icon")
            window.close()
        }

        // Back to what it was, on the tile and in the Dock's own memory.
        dockIcon.icon = before
        await settle(400)
    }

    private func opening(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0]
        guard let server = demo.folder(for: nas.places[0], on: nas) else { return }

        await go("/Photos", model)
        if let notes = entry("Trip notes.txt", model) {
            model.selection = [notes]
            model.quickLook()
            let shown = await wait(20, until: { model.previewURL != nil })
            let copy = model.previewURL
            check(
                "Quick Look gets a copy of the file to show",
                shown && copy.map { same($0, server.appendingPathComponent("Photos/Trip notes.txt")) } == true,
                copy?.lastPathComponent ?? model.notice?.message ?? "no copy"
            )
            await settle(600)
            model.previewURL = nil
            await settle(300)
            check("and deletes the copy when the preview closes", copy.map { !exists($0) } == true)
        }

        // What would open as a web page is given to Quick Look as text. The
        // samples go in a folder made for this and removed again.
        let pages = server.appendingPathComponent("Photos/Pages")
        let samples: [(name: String, asText: Bool)] = [
            ("page.html", true), ("page.xht", true), ("drawing.svg", true), ("saved.webarchive", true),
            ("link.webloc", true), ("link.url", true), ("README", true), ("notes.txt", false), ("photo.png", false),
        ]
        try? FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        for sample in samples {
            try? Data("<html><script>document.title = 'ran'</script></html>\n".utf8)
                .write(to: pages.appendingPathComponent(sample.name))
        }
        await go("/Photos/Pages", model)
        if let connector = model.session?.connector {
            var given: [String] = []
            for sample in samples {
                guard let file = entry(sample.name, model),
                      let copy = try? await TemporaryCopy.fetch(file, from: connector, under: TemporaryFiles.previews, forPreview: true)
                else {
                    given.append("no copy of \(sample.name)")
                    continue
                }
                given.append(copy.url.lastPathComponent)
                TemporaryFiles.removeCopy(at: copy.url, under: TemporaryFiles.previews)
            }
            check(
                "web pages, saved pages and link files are given to Quick Look as text",
                given == samples.map { $0.asText ? $0.name + ".txt" : $0.name },
                given.joined(separator: ", ")
            )
        }
        try? FileManager.default.removeItem(at: pages)
        await go("/Photos", model)

        // The file to open: one with the extension asked for, so the Mac
        // picks the app, or else the read-me.
        let editor = UserDefaults.standard.string(forKey: "UnibrowEditor").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let editorExtension = UserDefaults.standard.string(forKey: "UnibrowEditorExtension")
        let fileName = editorExtension.map { "Opened elsewhere.\($0)" } ?? "Read me.txt"
        let onServer = server.appendingPathComponent(fileName)
        if editorExtension != nil {
            try? Data("as it was on the server\n".utf8).write(to: onServer)
        }
        await go("/Photos", model)
        await go("/", model)
        guard let readme = entry(fileName, model) else { return check("\(fileName) is listed", false, names(model)) }
        let hasEditor = editor != nil || editorExtension != nil
        if !hasEditor {
            // No other app to hand the file to: the check plays the editor.
            app.editing.handOff = { _, _ in }
        }
        model.openInApp(readme, with: editor)
        let opened = await wait(30, until: { !self.app.editing.sessions.isEmpty || model.notice != nil })
        guard opened, let session = app.editing.sessions.first else {
            return check("opening a file in another app makes a copy to work on", false, model.notice?.message ?? "nothing happened")
        }
        check("opening a file in another app makes a copy to work on", same(session.localURL, onServer), session.localURL.path)
        await settle(500)
        picture("open-in-app")

        if hasEditor {
            // The app saves twice by itself: over the file, then by swapping
            // in a new one, the way most editors save.
            let name = session.appName ?? "another app"
            let first = await wait(40, until: { self.text(onServer).contains("wrote over the file") })
            check("a save made in \(name) by writing over the file is uploaded", first, text(onServer))
            let second = await wait(40, until: { self.text(onServer).contains("swapped in a new file") })
            check("a save made in \(name) by swapping in a new file is uploaded", second, text(onServer))
        } else {
            append("edited on the Mac\n", to: session.localURL)
            let uploaded = await wait(30, until: { self.text(onServer).contains("edited on the Mac") })
            check("saving the copy uploads it to the server", uploaded, "\(String(describing: app.editing.sessions.first?.state))")
            await settle(700)
            picture("saved")

            try? Data("changed by someone else\n".utf8).write(to: onServer)
            append("and edited again\n", to: session.localURL)
            let noticed = await wait(30, until: { self.app.editing.sessions.first?.state == .changedOnServer })
            check(
                "a save isn't uploaded over a file that changed on the server meanwhile",
                noticed && text(onServer) == "changed by someone else\n",
                "\(String(describing: app.editing.sessions.first?.state))"
            )
            await settle(500)
            picture("changed-on-server")
            app.editing.replaceServerCopy(session.id)
            let forced = await wait(30, until: { self.text(onServer).contains("and edited again") })
            check("until it's told to replace it", forced, text(onServer))
        }

        app.editing.stop(session.id)
        check("Done deletes the copy on this Mac", !exists(session.localURL) && app.editing.sessions.isEmpty)
        app.editing.handOff = nil
    }

    private func sheets(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0]
        guard let location = model.location else { return }

        model.passwordRequest = BrowserModel.PasswordRequest(
            machine: nas, kind: .smb, message: "That username and password weren't accepted.", location: location
        )
        await settle(900)
        picture("password")
        model.passwordRequest = nil
        await settle(600)

        model.isNamingNewFolder = true
        await settle(900)
        picture("new-folder")
        model.isNamingNewFolder = false
        await settle(600)

        model.machineForm = MachineFormRequest()
        await settle(900)
        picture("add-machine")
        model.machineForm = nil
        await settle(600)

        model.machineForm = MachineFormRequest(machine: nas)
        await settle(900)
        picture("edit-machine")
        model.machineForm = nil
        await settle(600)

        model.hostKeyChallenge = SSHHostKeyChallenge(
            host: "web.example.com", port: 2222, keyType: "ssh-ed25519",
            fingerprint: "SHA256:uNiBr0wDem0F1ngerpr1ntN0tARealOne0000000000", previousFingerprint: nil
        )
        await settle(900)
        picture("unknown-server")
        model.resolveHostKey(trusted: false)
        await settle(600)
    }

    /// The sidebar by itself, with a favorite in it. In its window it's
    /// drawn on glass, which a picture taken this way leaves out.
    private func sidebar(_ model: BrowserModel) async {
        guard canSavePictures else { return }
        await go("/Photos", model)
        let wasFavorite = model.isFavorite
        if !wasFavorite { model.toggleFavorite() }
        let view = SidebarView(model: model, machineForm: .constant(nil))
            .stores(app)
            .frame(width: 250, height: 460)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 250, height: 460), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Sidebar"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.alphaValue = 0
        window.orderBack(nil)
        await settle(900)
        picture("sidebar")
        window.orderOut(nil)
        if !wasFavorite { model.toggleFavorite() }
    }

    private func otherWindows() async {
        app.windowRequests.send(.settings)
        await settle(1_000)
        picture("settings")

        // The other appearance from the one the Mac is in.
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSApp.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
        await settle(900)
        picture(isDark ? "light" : "dark")
        NSApp.appearance = nil
    }

    /// Things the sandbox could get in the way of.
    private func systemAccess() {
        let downloads = BrowserModel.downloadsFolder
        let asGiven = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        note("downloads folder: \(downloads.path) (the Mac gives \(asGiven?.path ?? "nothing"))")
        let probe = downloads.appendingPathComponent("Unibrow check \(UUID().uuidString.prefix(8)).tmp")
        let wrote = (try? Data("check".utf8).write(to: probe)) != nil
        let readBack = (try? Data(contentsOf: probe)) == Data("check".utf8)
        try? FileManager.default.removeItem(at: probe)
        check("the Downloads folder can be written to", wrote && readBack && !exists(probe))

        let account = "unibrow-check-\(UUID().uuidString)"
        let kept = KeychainPasswordStore.shared.setPasswordVerified("check", for: account)
        KeychainPasswordStore.shared.removePassword(for: account)
        check("the Keychain keeps a password and gives it back", kept && KeychainPasswordStore.shared.password(for: account) == nil)
    }

    // MARK: - Helpers

    /// A browser window that's up. Being launched with files can open a
    /// second one, which the check leaves alone.
    private var browser: BrowserModel? {
        app.browsers.allObjects.first { $0.window != nil }
    }

    private var isIdle: Bool {
        app.queue.activeCount == 0
    }

    private var states: String {
        app.queue.jobs.map { "\($0.name): \($0.state)" }.joined(separator: "; ")
    }

    private func names(_ model: BrowserModel) -> String {
        model.entries.map(\.name).joined(separator: ", ")
    }

    private func entry(_ name: String, _ model: BrowserModel) -> RemoteFileEntry? {
        model.entries.first { $0.name == name }
    }

    private func go(_ path: String, _ model: BrowserModel) async {
        model.goInto(path)
        let arrived = await wait(until: { model.location?.path == path && model.phase == .loaded && !model.isListing })
        if !arrived { check("going to \(path)", false, "\(model.phase)") }
    }

    private func note(_ line: String) {
        lines.append(line)
        print(line)
        fflush(stdout)
    }

    private func check(_ what: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        if passed {
            note("ok   \(what)")
        } else {
            failures += 1
            let said = detail()
            note("FAIL \(what)\(said.isEmpty ? "" : " — \(said)")")
        }
    }

    private func wait(_ seconds: Double = 10, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return true
    }

    private func settle(_ milliseconds: Int = 400) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Presses a button in the alert on the window.
    private func press(_ title: String, _ model: BrowserModel) async -> Bool {
        guard await wait(until: { model.window?.attachedSheet != nil }), let sheet = model.window?.attachedSheet else { return false }
        await settle(250)
        guard let button = Self.buttons(in: sheet.contentView).first(where: { $0.title == title }) else {
            note("     (no “\(title)” button: \(Self.buttons(in: sheet.contentView).map(\.title)))")
            model.window?.endSheet(sheet, returnCode: .cancel)
            return false
        }
        button.performClick(nil)
        return await wait(until: { model.window?.attachedSheet == nil })
    }

    private static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return view.subviews.flatMap { subview in
            (subview as? NSButton).map { [$0] } ?? buttons(in: subview)
        }
    }

    /// A picture drawn small, to compare two whatever way each is stored.
    private func small(_ image: NSImage) -> [UInt8]? {
        let side = 24
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let bytes = bitmap.bitmapData else { return nil }
        return Array(UnsafeBufferPointer(start: bytes, count: side * side * 4))
    }

    /// Whether two small pictures are the same but for rounding.
    private func looksTheSame(_ first: [UInt8], _ second: [UInt8]) -> Bool {
        guard !first.isEmpty, first.count == second.count else { return false }
        let far = zip(first, second).filter { abs(Int($0) - Int($1)) > 24 }.count
        return far * 50 < first.count
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func same(_ first: URL, _ second: URL) -> Bool {
        FileManager.default.contentsEqual(atPath: first.path, andPath: second.path)
    }

    /// Whether two files, or two folders and everything in them, are the same.
    private func sameTree(_ first: URL, _ second: URL) -> Bool {
        guard (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return same(first, second) }
        guard listing(first) == listing(second) else { return false }
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: first.path)) ?? []
        return paths.allSatisfy { path in
            let inFirst = first.appendingPathComponent(path)
            let isFolder = (try? inFirst.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            return isFolder || same(inFirst, second.appendingPathComponent(path))
        }
    }

    private func text(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func append(_ text: String, to url: URL) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
        try? handle.close()
    }

    /// Everything under a folder with each file's size, to compare two.
    private func listing(_ folder: URL) -> [String] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return paths.sorted().map { path in
            let url = folder.appendingPathComponent(path)
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return values?.isDirectory == true ? "\(path)/" : "\(path) (\(values?.fileSize ?? -1))"
        }
    }

    // MARK: - Windows

    /// Keeps the app's windows out of sight, and from taking clicks, while
    /// the check runs. They're still drawn, so pictures of them work.
    private func hideWindows() {
        for window in NSApp.windows where window.alphaValue != 0 {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        }
    }

    /// Saves a picture of each window as it is now.
    private func picture(_ name: String) {
        pictures += 1
        guard canSavePictures else { return }
        var taken: [String: Int] = [:]
        for window in NSApp.windows where window.isVisible && window.frame.width >= 200 {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            var title = window.sheetParent != nil ? "sheet" : (window.title.isEmpty ? "window" : window.title)
            title = title.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
            taken[title, default: 0] += 1
            let suffix = taken[title] == 1 ? "" : "-\(taken[title] ?? 0)"
            let file = String(format: "%02d-%@-%@%@.png", pictures, name, title, suffix)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(file))
        }
    }

    private func finish() {
        hider?.invalidate()
        for cleanup in cleanups { cleanup() }
        for session in app.editing.sessions { app.editing.stop(session.id) }
        note(failures == 0 ? "RESULT: every check passed" : "RESULT: \(failures) failed")
        if canSavePictures {
            try? (lines.joined(separator: "\n") + "\n").write(to: output.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        }
        try? FileManager.default.removeItem(at: work)
        TemporaryFiles.removeAll()
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
