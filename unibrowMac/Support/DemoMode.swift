#if DEBUG
import AppKit
import Citadel
import Combine
import CryptoKit
import Foundation
import SwiftTerm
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
/// - `-UnibrowCheckServer YES`, with the check: an SSH server was started
///   for it, so the terminal is tried against a real shell (see below).
///
/// Files the app is launched with (`open -a Unibrow.app file…`) are uploaded
/// by the check, and a folder among them is downloaded into. The Mac lets a
/// sandboxed app into those and nothing around them, which is also what it
/// does for files picked in a panel or dropped from Finder.
///
/// A folder among them called "Unibrow check server" isn't uploaded: it says
/// where an SSH server is that the check's script started on this Mac for
/// the terminal to be tried against (`scripts/mac.sh --check --servers`).
@MainActor
enum DemoMode {
    /// The files and folders the app was launched with, to upload.
    static var handedFiles: [URL] = []
    /// The SSH server started for the check, when there is one. The demo
    /// machines' terminals connect to it; their made-up addresses are never
    /// dialed.
    private(set) static var terminalServer: TerminalServer?

    /// An SSH server on this Mac that takes one key, both made for the check
    /// and thrown away after it.
    struct TerminalServer {
        static let folderName = "Unibrow check server"

        let port: Int
        let username = NSUserName()
        /// The fingerprint of the server's own key, as its "Unknown Host"
        /// alert should show it.
        let fingerprint: String
        private let privateKey: Curve25519.Signing.PrivateKey

        /// Reads what the script left in `folder`: the port, the key to
        /// sign in with and the server's fingerprint, each in a file.
        init?(folder: URL) {
            func read(_ name: String) -> String? {
                try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            }
            guard let port = read("port").flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
                  let fingerprint = read("fingerprint")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let key = read("client_key").flatMap({ try? Curve25519.Signing.PrivateKey(sshEd25519: $0) })
            else { return nil }
            self.port = port
            self.fingerprint = fingerprint
            privateKey = key
        }

        /// The machine's login, pointed at the server.
        func connection(for machine: Machine) -> SavedSSHConnection {
            SavedSSHConnection(
                id: machine.id, name: machine.name, host: "127.0.0.1", port: port, username: username,
                icon: machine.icon, location: machine.location, addresses: ["127.0.0.1"]
            )
        }

        var authentication: SSHAuthenticationMethod {
            .ed25519(username: username, privateKey: privateKey)
        }
    }

    /// Takes the files the app was launched with.
    static func take(_ urls: [URL]) {
        for url in urls {
            if url.lastPathComponent == TerminalServer.folderName {
                terminalServer = TerminalServer(folder: url)
            } else {
                handedFiles.append(url)
            }
        }
    }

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
            try? await Task.sleep(for: .seconds(420))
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
        await iconView(model)
        await transfers(model, demo)
        await copies(model, demo)
        await direct(model, demo)
        await changes(model, demo)
        await handedFiles(model, demo)
        await opening(model, demo)
        await sheets(model, demo)
        await sidebar(model)
        await terminal(model, demo)
        await otherWindows()
        await menuBar(demo)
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

    /// The folder as icons: the same files, selection, keys and menu as the
    /// list, and the choice remembered.
    private func iconView(_ model: BrowserModel) async {
        let styleBefore = UserDefaults.standard.string(forKey: BrowserModel.viewStyleKey)
        let windowStyleBefore = model.viewStyle
        cleanups.append {
            model.viewStyle = windowStyleBefore
            UserDefaults.standard.set(styleBefore, forKey: BrowserModel.viewStyleKey)
        }
        model.viewStyle = .list
        let window = model.window
        func grid() -> FileIconCollectionView? { Self.views(FileIconCollectionView.self, in: window?.contentView).first }
        func table() -> FileTableView? { Self.views(FileTableView.self, in: window?.contentView).first }
        func names(_ grid: FileIconCollectionView) -> [String] {
            (0..<grid.numberOfItems(inSection: 0)).compactMap {
                (grid.item(at: IndexPath(item: $0, section: 0)) as? FileIconItem)?.textField?.stringValue
            }
        }
        _ = await wait(until: { table() != nil })

        let viewMenu = NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu?.items ?? []
        let viewItems = viewMenu.map(\.title)
        check(
            "the View menu switches between icons and a list, and sorts",
            ["as Icons", "as List", "Sort By"].allSatisfy(viewItems.contains)
                && viewMenu.first { $0.title == "as Icons" }?.keyEquivalent == "1"
                && viewMenu.first { $0.title == "as List" }?.keyEquivalent == "2",
            viewItems.joined(separator: ", ")
        )

        model.viewStyle = .icons
        guard await wait(until: { grid() != nil && table() == nil }), let icons = grid() else {
            return check("as Icons shows the folder as icons", false)
        }
        icons.layoutSubtreeIfNeeded()
        check("as Icons shows the folder as icons", names(icons) == model.entries.map(\.name), names(icons).joined(separator: ", "))
        check(
            "and is remembered for the next window",
            UserDefaults.standard.string(forKey: BrowserModel.viewStyleKey) == FileViewStyle.icons.rawValue
        )

        if let photos = entry("Photos", model) {
            model.selection = [photos]
            let shown = await wait(until: { icons.selectionIndexPaths.map(\.item) == [3] })
            check("what's selected is selected among the icons", shown, "\(icons.selectionIndexPaths.map(\.item))")
        }
        await settle()
        picture("icons")

        window?.makeFirstResponder(icons)
        pressKey("r", code: 15, in: window)
        let typed = await wait(until: { model.selection.map(\.name) == ["Read me.txt"] })
        check("typing a name's start selects it among the icons", typed, model.selection.map(\.name).joined(separator: ", "))

        pressKey("\r", code: 36, in: window)
        let editor = { (window?.firstResponder as? NSTextView).flatMap { $0.isDescendant(of: icons) ? $0 : nil } }
        let renaming = await wait(until: { editor() != nil })
        check(
            "Return starts renaming it, with the name and not the extension selected",
            renaming && editor()?.selectedRange == NSRange(location: 0, length: 7),
            "\(String(describing: editor()?.selectedRange))"
        )
        pressKey("\u{1b}", code: 53, in: window)
        let cancelled = await wait(until: { window?.firstResponder === icons })
        await settle()
        check(
            "Escape stops renaming and leaves the name alone",
            cancelled && entry("Read me.txt", model) != nil && model.activity == nil,
            "\(String(describing: window?.firstResponder)): \(names(icons).joined(separator: ", "))"
        )

        if let first = icons.item(at: IndexPath(item: 0, section: 0))?.view, let iconWindow = window {
            let point = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: iconWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
            if let click, let menu = icons.menu(for: click) {
                menu.delegate?.menuNeedsUpdate?(menu)
                let items = menu.items.map(\.title)
                check(
                    "right-clicking an icon selects it and offers what the list does",
                    model.selection.map(\.name) == ["Backups"] && ["Open", "Download", "Copy To…", "Rename", "Delete…"].allSatisfy(items.contains),
                    "\(model.selection.map(\.name)): \(items.joined(separator: ", "))"
                )
            } else {
                check("right-clicking an icon selects it and offers what the list does", false, "no menu")
            }
        }

        model.goInto("/Movies")
        _ = await wait(until: { model.location?.path == "/Movies" && model.phase == .loaded && !model.isListing })
        model.sort = FileSort(key: .size, ascending: false)
        let sorted = await wait(until: { grid().map(names)?.first == "Tears of Steel.mov" })
        check("Sort By sorts the icons too", sorted, grid().map(names)?.joined(separator: ", ") ?? "no icons")
        model.sort = FileSort()
        model.goUp()
        _ = await wait(until: { model.location?.path == "/" && !model.isListing })

        model.viewStyle = .list
        let backToList = await wait(until: { table() != nil && grid() == nil })
        check("as List goes back to the list", backToList)
        model.selection = []
    }

    /// Hands a key straight to a window, for the window's first responder.
    /// The check's windows are never key, so a key sent through the app
    /// would reach none of them.
    private func pressKey(_ characters: String, code: UInt16, in window: NSWindow?) {
        guard let window else { return }
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { return }
            window.sendEvent(event)
        }
    }

    private static func views<View: NSView>(_ kind: View.Type, in view: NSView?) -> [View] {
        guard let view else { return [] }
        return view.subviews.flatMap { subview in
            (subview as? View).map { [$0] } ?? views(kind, in: subview)
        }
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
        app.requestWindow(.transfers)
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

    /// Copy To…: from one machine to another, to a folder picked in its sheet.
    private func copies(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0], web = demo.machines[1], mini = demo.machines[2]
        guard let media = demo.folder(for: nas.places[0], on: nas),
              let webDisk = demo.folder(for: web.places[0], on: web),
              let miniHome = demo.folder(for: mini.places[0], on: mini) else {
            return check("the machines to copy between have folders", false)
        }
        let notes = media.appendingPathComponent("Photos/Trip notes.txt")
        let arrived = miniHome.appendingPathComponent("Documents/From the NAS")

        // Two files to another machine, into a folder made on the way.
        await go("/Photos", model)
        model.selection = model.entries.filter { ["IMG_2041.png", "Trip notes.txt"].contains($0.name) }
        guard let chooser = await openCopySheet(model) else { return }
        await settle(700)
        picture("copy-to")
        check(
            "Copy To opens a sheet with nowhere chosen yet",
            chooser.phase == .empty && model.copyRequest?.destination == nil, "\(chooser.phase)"
        )

        chooser.sidebarSelection = .place(machineID: mini.id, placeID: mini.placeID(of: mini.places[0]))
        let listed = await wait(until: { chooser.phase == .loaded && chooser.location?.path == "/" && !chooser.isListing })
        check(
            "choosing a machine in the sheet lists its folders",
            listed && chooser.entries.map(\.name) == ["Desktop", "Documents", "Downloads", "Pictures"], names(chooser)
        )
        chooser.selection = chooser.entries.filter { $0.name == "Pictures" }
        check(
            "a folder selected in the sheet is where the copy would go",
            model.copyRequest?.destination?.location.path == "/Pictures", model.copyRequest?.destination?.location.path ?? "nowhere"
        )

        chooser.goInto("/Documents")
        _ = await wait(until: { chooser.location?.path == "/Documents" && chooser.phase == .loaded && !chooser.isListing })
        check(
            "with nothing selected, it's the folder that's open",
            model.copyRequest?.destination?.location.path == "/Documents", model.copyRequest?.destination?.location.path ?? "nowhere"
        )
        chooser.isNamingNewFolder = true
        await settle(900)
        picture("copy-to-new-folder")
        chooser.isNamingNewFolder = false
        await settle(600)
        chooser.makeFolder(named: "From the NAS")
        let made = await wait(until: { model.copyRequest?.destination?.location.path == "/Documents/From the NAS" })
        check("New Folder in the sheet makes one and selects it", made && exists(arrived), names(chooser))
        await settle(500)
        picture("copy-to-folder")

        // Return is the Copy Here button.
        var jobsBefore = app.queue.jobs.count
        await typeKey("\r", code: 36, in: model.window?.attachedSheet)
        var done = await wait(30, until: { model.copyRequest == nil && self.isIdle && self.app.queue.jobs.count == jobsBefore + 2 })
        let copied = app.queue.jobs.suffix(2)
        check(
            "Copy Here, pressed with Return, closes the sheet and copies to the other machine",
            done && copied.allSatisfy { $0.direction == .copy && $0.state == .finished }, states
        )
        check(
            "the copies match the originals, which are still there",
            same(arrived.appendingPathComponent("Trip notes.txt"), notes)
                && same(arrived.appendingPathComponent("IMG_2041.png"), media.appendingPathComponent("Photos/IMG_2041.png"))
        )
        check("and the sheet's connection is closed", chooser.session == nil)
        await settle(700)
        picture("copied")

        // The same file again: the sheet opens where the last copy went, and
        // the name that's taken is asked about.
        model.selection = model.entries.filter { $0.name == "Trip notes.txt" }
        guard let again = await openCopySheet(model) else { return }
        let remembered = await wait(until: { again.phase == .loaded && again.location?.path == "/Documents/From the NAS" })
        check("the sheet opens where the last copy went", remembered, again.location?.path ?? "nowhere")
        model.copyToChosenFolder()
        let asked = await alertShows("Keep Both", model)
        await settle(400)
        picture("copy-name-taken")
        check("copying a name that's taken there asks first", asked)
        let keptBoth = await press("Keep Both", model)
        _ = await wait(30, until: { self.isIdle && self.exists(arrived.appendingPathComponent("Trip notes 2.txt")) })
        check(
            "Keep Both copies it under a new name",
            keptBoth && same(arrived.appendingPathComponent("Trip notes 2.txt"), notes), listing(arrived).joined(separator: ", ")
        )

        try? Data("an older copy\n".utf8).write(to: arrived.appendingPathComponent("Trip notes.txt"))
        _ = await openCopySheet(model, at: "/Documents/From the NAS")
        model.copyToChosenFolder()
        let replaced = await alertShows("Replace", model) ? await press("Replace", model) : false
        _ = await wait(30, until: { self.isIdle && self.same(arrived.appendingPathComponent("Trip notes.txt"), notes) })
        check("Replace puts the copy in the old one's place", replaced && same(arrived.appendingPathComponent("Trip notes.txt"), notes))

        jobsBefore = app.queue.jobs.count
        _ = await openCopySheet(model, at: "/Documents/From the NAS")
        model.copyToChosenFolder()
        let skipped = await alertShows("Skip", model) ? await press("Skip", model) : false
        await settle(300)
        check("Skip copies nothing", skipped && app.queue.jobs.count == jobsBefore)

        // A folder, to a machine reached over SFTP.
        await go("/", model)
        model.selection = model.entries.filter { $0.name == "Music" }
        if let sheet = await openCopySheet(model, at: "/Documents/From the NAS") {
            sheet.sidebarSelection = .place(machineID: web.id, placeID: web.placeID(of: web.places[0]))
            let there = await wait(until: { sheet.phase == .loaded && sheet.location?.path == "/var/www" && !sheet.isListing })
            check("an SFTP place opens in the sheet at its start folder", there, sheet.location?.path ?? "nowhere")
            model.copyToChosenFolder()
            done = await wait(30, until: { model.copyRequest == nil && self.isIdle && self.exists(webDisk.appendingPathComponent("var/www/Music")) })
            check(
                "a folder copies with everything in it",
                done && sameTree(webDisk.appendingPathComponent("var/www/Music"), media.appendingPathComponent("Music")),
                "\(listing(webDisk.appendingPathComponent("var/www/Music")).joined(separator: ", ")) — \(states)"
            )
        }

        // Into the folder it's already in: a second copy, without asking,
        // and the window showing that folder reloads.
        await go("/Photos", model)
        model.selection = model.entries.filter { $0.name == "Trip notes.txt" }
        if let sheet = await openCopySheet(model, at: "/var/www") {
            sheet.sidebarSelection = .place(machineID: nas.id, placeID: nas.placeID(of: nas.places[0]))
            _ = await wait(until: { sheet.phase == .loaded && sheet.location?.path == "/" && sheet.session?.isShare == true && !sheet.isListing })
            sheet.goInto("/Photos")
            _ = await wait(until: { sheet.location?.path == "/Photos" && sheet.phase == .loaded && !sheet.isListing })
            model.copyToChosenFolder()
            let doubled = await wait(30, until: { self.isIdle && model.entries.contains { $0.name == "Trip notes 2.txt" } })
            check(
                "copying into the folder it's in makes a second copy without asking, and the window shows it",
                doubled && model.window?.attachedSheet == nil && same(media.appendingPathComponent("Photos/Trip notes 2.txt"), notes),
                names(model)
            )
            try? FileManager.default.removeItem(at: media.appendingPathComponent("Photos/Trip notes 2.txt"))
            model.reload()
            _ = await wait(until: { !model.entries.contains { $0.name == "Trip notes 2.txt" } && !model.isListing })
        }

        // A folder into itself.
        await go("/", model)
        model.selection = model.entries.filter { $0.name == "Photos" }
        if let sheet = await openCopySheet(model, at: "/Photos") {
            sheet.goInto("/Photos/To sort")
            _ = await wait(until: { sheet.location?.path == "/Photos/To sort" && sheet.phase == .loaded && !sheet.isListing })
            jobsBefore = app.queue.jobs.count
            model.copyToChosenFolder()
            let refused = await wait(until: { sheet.notice != nil })
            await settle(600)
            picture("copy-into-itself")
            check(
                "a folder can't be copied into itself, and the sheet stays up for another choice",
                refused && model.copyRequest != nil && app.queue.jobs.count == jobsBefore, sheet.notice?.title ?? "nothing was said"
            )
            sheet.notice = nil
            await settle(500)
            // Escape is the Cancel button.
            await typeKey("\u{1B}", code: 53, in: model.window?.attachedSheet)
            let closed = await wait(until: { model.copyRequest == nil && model.window?.attachedSheet == nil })
            check(
                "Cancel, pressed with Escape, closes the sheet and its connection, copying nothing",
                closed && sheet.session == nil && app.queue.jobs.count == jobsBefore
            )
            if !closed { model.copyRequest = nil }
        }
        check("nothing was left half-copied", !(listing(miniHome) + listing(webDisk)).contains { $0.contains("unibrow-partial") })
        await settle(400)
    }

    /// Copy To…, with the machine the things are on sending them itself.
    /// The made-up machines each have a shell and a stand-in for `ssh`, so
    /// the real scripts run, and nothing leaves this Mac.
    private func direct(_ model: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0], web = demo.machines[1], mini = demo.machines[2]
        guard nas.places.count > 1,
              let media = demo.folder(for: nas.places[0], on: nas),
              let documents = demo.folder(for: nas.places[1], on: nas),
              let www = demo.folder(for: web.places[0], on: web)?.appendingPathComponent("var/www"),
              let miniHome = demo.folder(for: mini.places[0], on: mini) else {
            return check("the machines to copy directly between have folders", false)
        }
        let key = demo.home(of: nas).appendingPathComponent(".ssh/unibrow_transfers_ed25519")
        let allowed = demo.home(of: web).appendingPathComponent(".ssh/authorized_keys")
        let jobFiles = demo.home(of: nas).appendingPathComponent(".cache/unibrow-transfers")
        let notes = media.appendingPathComponent("Photos/Trip notes.txt")
        let webPlace = SidebarItem.place(machineID: web.id, placeID: web.placeID(of: web.places[0]))
        var added: [URL] = []
        defer { for url in added { try? FileManager.default.removeItem(at: url) } }

        // The sheet starts with the way last used. Here that's "Directly".
        let preferred = UserDefaults.standard.object(forKey: BrowserModel.copiesDirectlyKey)
        cleanups.append { UserDefaults.standard.set(preferred, forKey: BrowserModel.copiesDirectlyKey) }
        UserDefaults.standard.set(true, forKey: BrowserModel.copiesDirectlyKey)

        /// Why the folder chosen in the sheet can't be sent to directly.
        func obstacle() -> String? {
            model.copyRequest?.destination.flatMap { model.whyNotDirectly(to: $0) }
        }
        /// Selects `name` in `folder` and opens the sheet, which starts in
        /// `last`, where the copy before went. Then to the web server's
        /// folder, if it isn't there already.
        func chooseWebServer(for name: String, in folder: String, last: String) async -> Bool {
            await go(folder, model)
            model.selection = model.entries.filter { $0.name == name }
            guard let sheet = await openCopySheet(model, at: last) else { return false }
            if sheet.session?.machineID != web.id { sheet.sidebarSelection = webPlace }
            return await wait(until: {
                sheet.session?.machineID == web.id && sheet.phase == .loaded && sheet.location?.path == "/var/www" && !sheet.isListing
            })
        }
        /// Presses Return in the sheet, which is its Copy Here button,
        /// once the sheet has caught up with where it is and the button
        /// can be pressed.
        func copyHere() async {
            _ = await wait(until: { model.copyRequest?.destination != nil })
            await settle(500)
            await typeKey("\r", code: 36, in: model.window?.attachedSheet)
        }

        // What the sheet offers, and where it can't.
        var ready = await chooseWebServer(for: "Trip notes.txt", in: "/Photos", last: "/Photos")
        await settle(700)
        picture("copy-directly")
        check(
            "a machine with SSH can be asked to send to another with SSH",
            ready && model.canSendDirectly && obstacle() == nil, obstacle() ?? "\(model.canSendDirectly)"
        )
        if let sheet = model.copyRequest?.chooser {
            sheet.sidebarSelection = .place(machineID: mini.id, placeID: mini.placeID(of: mini.places[0]))
            _ = await wait(until: { sheet.session?.machineID == mini.id && sheet.phase == .loaded && !sheet.isListing })
            await settle(700)
            picture("copy-directly-no-ssh")
            check(
                "but not to one without SSH, and the sheet says why",
                obstacle()?.contains("Mac mini isn't set up for SSH") == true, obstacle() ?? "no reason given"
            )
        }
        var jobsBefore = app.queue.jobs.count
        await copyHere()
        var done = await wait(30, until: { model.copyRequest == nil && self.isIdle && self.app.queue.jobs.count == jobsBefore + 1 })
        added.append(miniHome.appendingPathComponent("Trip notes.txt"))
        check(
            "copying there anyway goes through this Mac",
            done && app.queue.jobs.last?.isDirect == false && same(miniHome.appendingPathComponent("Trip notes.txt"), notes), states
        )

        // To a machine it has never signed in to: it asks first.
        jobsBefore = app.queue.jobs.count
        ready = await chooseWebServer(for: "Trip notes.txt", in: "/Photos", last: "/")
        await copyHere()
        var asked = await alertShows("Set Up and Copy Directly", model)
        var said = alertText(model)
        await settle(400)
        picture("copy-directly-consent")
        check(
            "sending to a machine it has never signed in to asks first, saying what would change",
            ready && asked && said.contains("Let Attic NAS sign in to Web Server?") && said.contains("~/.ssh/authorized_keys on Web Server")
                && said.contains("“deploy”"),
            said
        )
        check("nothing is set up before the answer", !exists(key) && !exists(allowed))
        let backedOut = await press("Cancel", model)
        _ = await wait(until: { model.activity == nil })
        check(
            "Cancel copies nothing and sets up nothing",
            backedOut && app.queue.jobs.count == jobsBefore && !exists(key) && !exists(allowed)
                && !exists(www.appendingPathComponent("Trip notes.txt")) && model.notice == nil,
            model.notice?.title ?? states
        )

        ready = await chooseWebServer(for: "Trip notes.txt", in: "/Photos", last: "/var/www")
        await copyHere()
        asked = await alertShows("Copy Through This Mac", model)
        let detoured = await press("Copy Through This Mac", model)
        done = await wait(30, until: { self.isIdle && self.app.queue.jobs.count == jobsBefore + 1 && model.activity == nil })
        added.append(www.appendingPathComponent("Trip notes.txt"))
        check(
            "Copy Through This Mac copies it the usual way, still setting up nothing",
            ready && asked && detoured && done && app.queue.jobs.last?.isDirect == false && app.queue.jobs.last?.state == .finished
                && same(www.appendingPathComponent("Trip notes.txt"), notes) && !exists(key) && !exists(allowed),
            states
        )

        jobsBefore = app.queue.jobs.count
        ready = await chooseWebServer(for: "IMG_2042.png", in: "/Photos", last: "/var/www")
        await copyHere()
        asked = await alertShows("Set Up and Copy Directly", model)
        let agreed = await press("Set Up and Copy Directly", model)
        done = await wait(30, until: { self.isIdle && self.app.queue.jobs.count == jobsBefore + 1 && model.activity == nil })
        let photo = media.appendingPathComponent("Photos/IMG_2042.png")
        let sent = www.appendingPathComponent("IMG_2042.png")
        added.append(sent)
        check(
            "Set Up makes a key on the one machine and lets it in to the other",
            ready && asked && agreed && exists(key) && text(allowed).hasPrefix("ssh-ed25519 ")
                && text(allowed) == text(key.appendingPathExtension("pub")) && text(allowed).contains("unibrow transfers from Attic NAS"),
            text(allowed)
        )
        check(
            "and the machine sends the file itself, dated like the original",
            done && app.queue.jobs.last?.isDirect == true && app.queue.jobs.last?.state == .finished && same(sent, photo)
                && abs(modified(sent).timeIntervalSince(modified(photo))) < 1,
            "\(states) — \(modified(sent)) / \(modified(photo))"
        )
        check("its own log of the copy is cleared away", listing(jobFiles).isEmpty, listing(jobFiles).joined(separator: ", "))
        await settle(700)
        picture("copied-directly")

        // A folder that's there already: deleted and replaced, not merged,
        // and this time with nothing to ask about signing in.
        try? Data("from before\n".utf8).write(to: www.appendingPathComponent("Music/old.txt"))
        jobsBefore = app.queue.jobs.count
        ready = await chooseWebServer(for: "Music", in: "/", last: "/var/www")
        await copyHere()
        let replacing = await alertShows("Replace", model)
        said = alertText(model)
        let offersMerge = Self.buttons(in: model.window?.attachedSheet?.contentView).contains { $0.title == "Merge" }
        await settle(400)
        picture("copy-directly-replace")
        check(
            "a folder that's there would be replaced, not merged, and the question says so",
            ready && replacing && !offersMerge && said.contains("Replacing deletes the folder that's there"), said
        )
        let replaced = replacing ? await press("Replace", model) : false
        done = await wait(60, until: { self.isIdle && self.app.queue.jobs.count == jobsBefore + 1 && model.activity == nil })
        check(
            "Replace swaps the folder for the one sent, with no asking about the key again",
            replaced && done && app.queue.jobs.last?.isDirect == true && app.queue.jobs.last?.state == .finished
                && sameTree(www.appendingPathComponent("Music"), media.appendingPathComponent("Music"))
                && !exists(www.appendingPathComponent("Music/old.txt")),
            "\(listing(www.appendingPathComponent("Music")).joined(separator: ", ")) — \(states)"
        )

        // To another place on the same machine: no key comes into it.
        jobsBefore = app.queue.jobs.count
        await go("/Photos", model)
        model.selection = model.entries.filter { $0.name == "Trip notes.txt" }
        if let sheet = await openCopySheet(model, at: "/var/www") {
            let place = nas.placeID(of: nas.places[1])
            sheet.sidebarSelection = .place(machineID: nas.id, placeID: place)
            ready = await wait(until: { sheet.session?.placeID == place && sheet.phase == .loaded && sheet.location?.path == "/" && !sheet.isListing })
            await settle(700)
            picture("copy-directly-one-machine")
            await copyHere()
            done = await wait(30, until: { model.copyRequest == nil && self.isIdle && self.app.queue.jobs.count == jobsBefore + 1 && model.activity == nil })
            added.append(documents.appendingPathComponent("Trip notes.txt"))
            check(
                "a copy that stays on one machine is done by that machine, with nothing asked",
                ready && done && model.window?.attachedSheet == nil && app.queue.jobs.last?.isDirect == true
                    && app.queue.jobs.last?.state == .finished && same(documents.appendingPathComponent("Trip notes.txt"), notes)
                    && !exists(demo.home(of: nas).appendingPathComponent(".ssh/authorized_keys")),
                states
            )
        }

        // A big one, slowed down so it can be caught half-way and stopped.
        demo.setSlow(true)
        jobsBefore = app.queue.jobs.count
        ready = await chooseWebServer(for: "Big Buck Bunny.mp4", in: "/Movies", last: "/")
        await copyHere()
        _ = await wait(30, until: { self.app.queue.jobs.count == jobsBefore + 1 })
        if ready, app.queue.jobs.count == jobsBefore + 1, let job = app.queue.jobs.last {
            let moving = await wait(30, until: { job.progress.bytesDone > 0 || job.state.isOver })
            await settle(1_500)
            picture("transferring-directly")
            check(
                "a big one shows how far it's got while the machine sends it",
                moving && job.state == .running && job.carriesOnAlone && job.progress.bytesTotal == 165_989_580,
                "\(states) — \(job.progress.bytesDone) of \(job.progress.bytesTotal ?? -1)"
            )
            app.queue.cancel(job)
            _ = await wait(30, until: { job.state.isOver })
            check("stopping it stops the machine, ending as cancelled", job.state == .cancelled, "\(job.state)")
            await settle(800)
            let leftovers = listing(www).filter { $0.contains("Big Buck") || $0.contains("unibrow-partial") }
            check("and leaves nothing half-written there", leftovers.isEmpty, leftovers.joined(separator: ", "))
            check("or among the machine's own files", listing(jobFiles).isEmpty, listing(jobFiles).joined(separator: ", "))
            picture("stopped-directly")
        } else {
            check("a big file starts copying directly", false, states)
        }
        demo.setSlow(false)

        // A machine whose SSH password isn't known is asked for it as the
        // copy starts, which is just as the Copy To sheet closes. The
        // made-up machines never need one, so it's asked for here.
        await go("/Photos", model)
        model.selection = model.entries.filter { $0.name == "Trip notes.txt" }
        if await openCopySheet(model, at: "/var/www") != nil {
            await settle(500)
            model.copyRequest = nil
            let answer = Task { await model.askForSSHPassword(of: nas) }
            var asking = await wait(until: { model.passwordRequest != nil && self.isPasswordSheet(model.window?.attachedSheet) })
            await settle(500)
            picture("copy-directly-password")
            check("a password needed as the Copy To sheet closes is asked for in a sheet of its own", asking, "\(model.passwordRequest != nil)")
            await typeKey("\u{1B}", code: 53, in: model.window?.attachedSheet)
            let none = await answer.value
            check("Cancel there gives no password, and the copy would go no further", asking && none == nil && model.passwordRequest == nil)

            let again = Task { await model.askForSSHPassword(of: nas) }
            asking = await wait(until: { model.passwordRequest != nil && self.isPasswordSheet(model.window?.attachedSheet) })
            if let request = model.passwordRequest { model.submitPassword("made up", remember: false, for: request) }
            let given = await again.value
            let closed = await wait(until: { model.window?.attachedSheet == nil })
            check("a password typed there is handed to what asked", asking && given == "made up" && closed, given ?? "nothing")
        }

        // Whatever went wrong above, no sheet is left up for the steps after.
        if let sheet = model.window?.attachedSheet {
            check("the direct copies left no question unanswered", false, alertText(model))
            model.window?.endSheet(sheet, returnCode: .cancel)
        }
        model.copyRequest = nil
        await go("/Photos", model)
    }

    /// What the alert on the window says, title and all.
    private func alertText(_ model: BrowserModel) -> String {
        Self.texts(in: model.window?.attachedSheet?.contentView).joined(separator: "\n")
    }

    private static func texts(in view: NSView?) -> [String] {
        guard let view else { return [] }
        return view.subviews.flatMap { subview in
            ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + texts(in: subview)
        }
    }

    /// Whether a sheet is the one that asks for a password.
    private func isPasswordSheet(_ sheet: NSWindow?) -> Bool {
        func hasPasswordField(_ view: NSView?) -> Bool {
            guard let view else { return false }
            return view is NSSecureTextField || view.subviews.contains { hasPasswordField($0) }
        }
        return hasPasswordField(sheet?.contentView)
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Chooses Copy To… for what's selected and waits for its sheet. With
    /// `path`, also for the sheet to have opened that folder, which is where
    /// the last copy went.
    private func openCopySheet(_ model: BrowserModel, at path: String? = nil) async -> BrowserModel? {
        model.chooseWhereToCopy()
        guard let chooser = model.copyRequest?.chooser, await wait(until: { model.window?.attachedSheet != nil }) else {
            check("Copy To opens its sheet", false, "\(model.selection.count) selected")
            return nil
        }
        if let path {
            let there = await wait(until: { chooser.phase == .loaded && chooser.location?.path == path && !chooser.isListing })
            if !there { check("the Copy To sheet opened \(path)", false, "\(chooser.phase) at \(chooser.location?.path ?? "nowhere")") }
        }
        return chooser
    }

    /// Waits for an alert on the window with a button called `title`. A
    /// sheet that's on its way out isn't one.
    private func alertShows(_ title: String, _ model: BrowserModel) async -> Bool {
        await wait(until: { Self.buttons(in: model.window?.attachedSheet?.contentView).contains { $0.title == title } })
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

    // MARK: Terminal

    /// The terminal and quick action windows. With an SSH server started for
    /// the check they're tried against a real shell on it; without one, only
    /// what they say when there's nothing to connect to.
    private func terminal(_ browser: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0]

        check(
            "a terminal is offered on the machines with SSH, and no others",
            app.terminalMachines.map(\.name) == ["Attic NAS", "Web Server"], app.terminalMachines.map(\.name).joined(separator: ", ")
        )
        check(
            "the way to a folder is typed so that nothing in its name is read as a command",
            TerminalWindows.changeFolder(to: "/srv/it's here; rm -rf ~") == "cd '/srv/it'\\''s here; rm -rf ~'\r"
        )
        let opens = ["https://example.com/a?b=c", "  http://example.com/x  "]
        let stays = ["file:///etc/passwd", "ssh://example.com", "javascript:alert(1)", "x-apple.systempreferences:", "https://", "example.com", ""]
        check(
            "a link in a terminal opens only if it's a web address",
            opens.allSatisfy { TerminalLinks.webAddress($0) != nil } && stays.allSatisfy { TerminalLinks.webAddress($0) == nil }
        )
        let summary = AppModel.importSummary(machines: 2, favorites: 1, snippets: 3)
        check("a backup's summary counts what it added", summary.hasPrefix("Added 2 machines, 1 favorite, and 3 snippets."), summary)

        let menus = NSApp.mainMenu?.items ?? []
        let terminalMenu = menus.first { $0.title == "Terminal" }?.submenu?.items.map(\.title) ?? []
        let wanted = ["New Terminal On", "Snippets", "Quick Actions", "Edit Snippets…", "Clear Scrollback", "Find…", "Find Next", "Bigger Text"]
        check("the Terminal menu is in the menu bar", wanted.allSatisfy(terminalMenu.contains), terminalMenu.joined(separator: ", "))
        let fileMenu = menus.first { $0.title == "File" }?.submenu?.items.map(\.title) ?? []
        check(
            "tabs and quick actions have no New Window of their own in the File menu, and New Tab is there",
            fileMenu.filter { $0.hasPrefix("New") } == ["New Window", "New Tab", "New Folder…"], fileMenu.joined(separator: ", ")
        )

        await snippetWindows(nas)

        let expectsServer = UserDefaults.standard.bool(forKey: "UnibrowCheckServer")
        if expectsServer { _ = await wait(until: { DemoMode.terminalServer != nil }) }
        if let server = DemoMode.terminalServer {
            await shells(on: server, browser, demo)
            await menuBarCommands(on: server, demo)
        } else {
            if expectsServer { check("the SSH server started for the check was handed over", false) }
            await nothingToConnectTo(nas)
        }
        await terminalInSidebar(browser, demo)
        let left = app.terminals.allObjects.filter { $0.window != nil || $0.phase == .connected }.map { "terminal “\($0.title)” (\($0.phase), \($0.window == nil ? "no window" : "in a window"))" }
            + app.quickActions.allObjects.map { "quick action “\($0.title)” (\($0.window == nil ? "no window" : "in a window"))" }
        check(
            "no terminal tab or quick action window is left open", left.isEmpty,
            left.joined(separator: "; ") + " — windows up: " + NSApp.windows.filter(\.isVisible).map(\.title).joined(separator: ", ")
        )
        for window in app.terminals.allObjects.map(\.window) + app.quickActions.allObjects.map(\.window) where window !== browser.window { window?.close() }
    }

    /// Settings → Terminal and → Snippets, the two editors, and a backup's
    /// snippets arriving. None of it needs a shell.
    private func snippetWindows(_ nas: Machine) async {
        let snippets = app.snippets
        check(
            "the demo has snippets of its own, apart from the real ones",
            snippets.snippets.count == 8 && snippets.folders.map(\.name) == ["Attic NAS", "Docker", "Web Server"],
            "\(snippets.snippets.count) snippets in \(snippets.folders.map(\.name))"
        )
        check(
            "a machine's terminal offers its own folders and the ones for every machine",
            snippets.folders(onMachine: nas.id).map(\.name) == ["Attic NAS", "Docker"]
        )

        // A backup from the iPhone brings its snippets and their folders.
        let folder = SnippetFolder(name: "From the iPhone", emoji: "📱")
        let backup = AppBackup(
            machines: [],
            snippetFolders: [folder],
            snippets: [
                SSHSnippet(name: "Brought over", command: "uptime", folderID: folder.id, isQuickAction: true),
                SSHSnippet(name: "Brought over too", command: "who"),
            ]
        )
        let file = work.appendingPathComponent("Check backup.json")
        let machinesBefore = app.machines.machines
        let favoritesBefore = app.favorites.favorites
        if let data = try? backup.encoded(), (try? data.write(to: file)) != nil {
            let first = try? app.importBackup(from: file).get()
            check(
                "importing a backup adds its snippets and their folders",
                first?.hasPrefix("Added 2 snippets.") == true && snippets.snippets.count == 10
                    && snippets.snippets(in: folder.id).map(\.name) == ["Brought over"] && snippets.folder(withID: folder.id)?.emoji == "📱",
                first ?? "couldn't be read"
            )
            let second = try? app.importBackup(from: file).get()
            check("importing it again adds nothing", second == "Everything in this backup is already here." && snippets.snippets.count == 10, second ?? "")
            check("…and it left the machines and favorites alone", app.machines.machines == machinesBefore && app.favorites.favorites == favoritesBefore)
        } else {
            check("a backup file was made to import", false)
        }

        // The two tabs in Settings. Which tab is open is remembered, so put it back.
        let defaults = UserDefaults.standard
        let tabBefore = defaults.object(forKey: SettingsView.tabKey)
        cleanups.append { defaults.set(tabBefore, forKey: SettingsView.tabKey) }
        for tab in [SettingsView.Tab.terminal, .snippets] {
            defaults.set(tab.rawValue, forKey: SettingsView.tabKey)
            app.requestWindow(.settings)
            await settle(1_000)
            picture("settings-\(tab.rawValue)")
        }
        defaults.set(tabBefore, forKey: SettingsView.tabKey)

        guard canSavePictures, let example = snippets.snippets.first(where: { $0.folderID != nil }),
              let itsFolder = snippets.folder(withID: example.folderID) else { return }
        await pictureAlone(SnippetEditor(draft: SnippetDraft(editing: example)), named: "snippet-editor", width: 480, height: 600)
        await pictureAlone(SnippetFolderEditor(draft: SnippetFolderDraft(editing: itsFolder)), named: "folder-editor", width: 480, height: 420)
    }

    /// Without a server: the windows say there's nothing to connect to, and
    /// the made-up addresses are never dialed.
    private func nothingToConnectTo(_ nas: Machine) async {
        note("     (no SSH server was started for the check, so no shell was opened: scripts/mac.sh --check --servers does that)")
        guard let terminal = await openTerminal(TerminalRequest(machineID: nas.id)) else { return check("a terminal window opened", false) }
        await settle(600)
        let said = if case .unavailable(let message) = terminal.phase { message.contains("demo machines") } else { false }
        check(
            "with nothing to connect to, a terminal says so and dials nothing",
            said && terminal.session == nil && app.pool.openConnectionCount == 0, "\(terminal.phase)"
        )
        picture("terminal-nothing-to-connect-to")
        await close(terminal.window)

        guard let snippet = app.snippets.quickActions.first else { return check("the demo has a quick action", false) }
        guard case .output(let request) = TerminalWindows.window(toRun: snippet, on: nas),
              let action = await openQuickAction(request) else { return check("a quick action window opened", false) }
        await settle(600)
        check(
            "…and so does a quick action",
            action.problem?.contains("demo machines") == true && action.run == nil && app.pool.openConnectionCount == 0, action.problem ?? "no problem said"
        )
        picture("quick-action-nothing-to-connect-to")
        await close(action.window)
    }

    /// With a server: a shell in a terminal window, and quick actions.
    private func shells(on server: DemoMode.TerminalServer, _ browser: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0], web = demo.machines[1]
        let defaults = UserDefaults.standard
        // The server's key is trusted by the check, and forgotten after it.
        SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port)
        cleanups.append { SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port) }

        // A shell, on a server that hasn't been seen before.
        guard let terminal = await openTerminal(TerminalRequest(machineID: nas.id)) else { return check("a terminal window opened", false) }
        let asked = await wait(until: { terminal.hostKeyChallenge != nil })
        check(
            "a server seen for the first time shows its key and asks",
            asked && terminal.hostKeyChallenge?.fingerprint == server.fingerprint && terminal.phase == .connecting, "\(terminal.phase)"
        )
        await settle(700)
        picture("terminal-unknown-server")
        let trusted = await press("Trust", in: terminal.window)
        let connected = await wait(15, until: { terminal.phase == .connected })
        check("trusting it opens a shell", trusted && connected, "\(terminal.phase)")
        guard connected, await wait(until: { terminal.view != nil }), let view = terminal.view else {
            await close(terminal.window)
            return
        }
        check(
            "the window is named for the machine and says who's signed in where",
            terminal.window?.title == "Attic NAS" && terminal.window?.subtitle == "sam@nas.local",
            "\(terminal.window?.title ?? "") / \(terminal.window?.subtitle ?? "")"
        )
        check("a terminal with a shell open counts when quitting asks", app.busyTerminalCount == 1, "\(app.busyTerminalCount)")

        // The keyboard.
        _ = await wait(3, until: { terminal.window?.firstResponder === view })
        check("the terminal has the keyboard as soon as it opens", terminal.window?.firstResponder === view)
        await settle(1_200)
        await typeLine("printf 'uni%sbrow\\n' X", into: view)
        check("what's typed reaches the shell, and what it prints is on the screen", await shows("uniXbrow", view), screen(view))

        // Snippets.
        let runs = SSHSnippet(name: "Check: runs", command: "printf 'snip%spet\\n' -")
        let waits = SSHSnippet(name: "Check: waits", command: "printf 'ty%sped\\n' -", runImmediately: false)
        terminal.type(runs)
        check("choosing a snippet types it and presses Return", await shows("snip-pet", view), screen(view))
        terminal.type(waits)
        let atPrompt = await shows(waits.command, view)
        await settle(500)
        check("a snippet that's only typed waits at the prompt", atPrompt && !view.text.contains("ty-ped"), screen(view))
        await typeKey("\r", code: 36, in: terminal.window)
        check("…until Return is pressed", await shows("ty-ped", view), screen(view))

        // What a program on the machine may do to this Mac.
        await typeLine("printf '\\033]0;%s\\007' 'check title'", into: view)
        let named = await wait(until: { terminal.window?.subtitle == "check title" })
        check("a program can name the window", named, terminal.remoteTitle)
        await typeLine("printf '\\033]0;%0300d\\007' 7", into: view)
        let long = await wait(until: { terminal.remoteTitle.count == 120 })
        terminal.setRemoteTitle("two\nlines \u{1B}[31mred")
        check("…but only one short line of it is used", long && terminal.remoteTitle == "twolines [31mred", "\(terminal.remoteTitle.count) characters")

        let clipboard = NSPasteboard.general.changeCount
        await typeLine("printf '\\033]52;c;dW5pYnJvdy1jaGVjaw==\\007\\033]52;c;?\\007'; printf 'as%sked\\n' -", into: view)
        let askedForClipboard = await shows("as-ked", view)
        await settle(500)
        // An answer would arrive as if typed, after what the line printed.
        // (Never the screen in the report here: a failure would have the clipboard on it.)
        let answered = view.text.components(separatedBy: "as-ked").last?.contains("52;c") != false
        let changed = NSPasteboard.general.changeCount != clipboard
        check(
            "a program on the machine can't set this Mac's clipboard or read it", askedForClipboard && !changed && !answered,
            !askedForClipboard ? "the line asking didn't run" : changed
                ? "the clipboard changed (by this, unless something was copied on this Mac just then)" : "it was answered"
        )
        check("links hidden behind other text and reading the screen back are off", !view.enableOsc8Hyperlinks && !view.enableRectangularAreaChecksum)

        // Settings reach a terminal that's open. They're the real settings, so put them back.
        let themeBefore = defaults.object(forKey: AppTheme.terminalStorageKey)
        let sizeBefore = defaults.object(forKey: StoredTerminalPreferences.fontSizeKey)
        let putBack = {
            defaults.set(themeBefore, forKey: AppTheme.terminalStorageKey)
            defaults.set(sizeBefore, forKey: StoredTerminalPreferences.fontSizeKey)
        }
        cleanups.append(putBack)
        defaults.set(AppTheme.paper.rawValue, forKey: AppTheme.terminalStorageKey)
        defaults.set(17, forKey: StoredTerminalPreferences.fontSizeKey)
        let restyled = await wait(until: { view.nativeBackgroundColor == AppTheme.paper.terminalBackgroundNSColor && view.font.pointSize == 17 })
        check("a theme and a text size chosen in Settings reach an open terminal", restyled, "\(view.font.pointSize) pt")
        await settle(500)
        picture("terminal-paper")
        putBack()
        _ = await wait(until: { view.font.pointSize != 17 })

        // Find. Not pictured: the bar starts with whatever was last searched for on this Mac.
        view.find(.showFindInterface)
        await settle(400)
        let bar = view.subviews.first { String(describing: type(of: $0)).contains("FindBar") }
        check("Find… shows a find bar in the terminal", bar?.isHidden == false)
        view.find(.hideFindInterface)
        await settle(300)
        check("…and it goes away again, back to the keyboard", bar?.isHidden == true && terminal.window?.firstResponder === view)
        picture("terminal")

        // Ending a shell, and opening another in the same window.
        terminal.disconnect()
        check("Disconnect ends the shell and doesn't call it a failure", terminal.phase == .ended(nil) && terminal.canReconnect, "\(terminal.phase)")
        await settle(600)
        picture("terminal-disconnected")
        terminal.connect()
        check("Reconnect opens another", await wait(15, until: { terminal.phase == .connected }), "\(terminal.phase)")
        await settle(1_200)
        await typeLine("exit", into: view)
        check("a shell told to exit ends the same way", await wait(until: { terminal.phase == .ended(nil) }), "\(terminal.phase)")

        // Open Terminal Here.
        let sftp = nas.placeID(of: .sftp(startFolder: nil))
        check("in a share, where the folder is on the machine's own disk isn't known", browser.isBrowsing && browser.terminalFolder == nil, browser.terminalFolder ?? "")
        browser.sidebarSelection = .place(machineID: nas.id, placeID: sftp)
        _ = await wait(until: { browser.phase == .loaded && browser.location?.placeID == sftp && !browser.isListing })
        await go("/home/sam/docker", browser)
        check("over SFTP it's the folder that's open", browser.terminalFolder == "/home/sam/docker", browser.terminalFolder ?? "nil")
        // A new terminal is a tab of the browser window in front.
        browser.window?.orderFront(nil)
        if let here = await openTerminal(TerminalWindows.request(for: nas, in: "/home/sam/docker")) {
            let went = await wait(20, until: { here.view?.text.contains("cd '/home/sam/docker'") == true })
            check(
                "a terminal opened from a folder types the way there once the shell is ready",
                went && here.phase == .connected && here.hostKeyChallenge == nil, here.view.map(screen) ?? "no view"
            )
            check("a machine can have more than one terminal", app.terminals.allObjects.filter { $0.window != nil }.count == 2)
            check(
                "…and one opened from a browser window is a tab of it",
                here.window.map { browser.window?.tabbedWindows?.contains($0) == true } == true, "\(browser.window?.tabbedWindows?.count ?? 0) tabs"
            )
            await close(here.window)
        } else {
            check("a second terminal window opened", false)
        }

        // A quick action: what it printed and how it ended.
        let quick = SSHSnippet(name: "Check: quick", command: "printf 'quick %s\\n' action; sh -c 'exit 3'", isQuickAction: true)
        app.snippets.add(quick)
        if case .output(let request) = TerminalWindows.window(toRun: quick, on: web), let action = await openQuickAction(request) {
            let finished = await wait(40, until: { action.run?.state == .finished(exitCode: 3) })
            check(
                "a quick action runs on its machine and says how it ended",
                finished && action.run?.output == "quick action\n", "\(String(describing: action.run?.state))"
            )
            check(
                "its window is named for it and its machine",
                action.window?.title == "Check: quick" && action.window?.subtitle == "Web Server",
                "\(action.window?.title ?? "") / \(action.window?.subtitle ?? "")"
            )
            _ = await wait(until: { action.view?.screenText.contains("quick action") == true })
            check(
                "it shows what the command printed and none of how it was run",
                action.view?.screenText.hasPrefix("quick action") == true && action.view?.text.contains("UNIBROW_") == false
            )
            await settle(500)
            picture("quick-action")

            // Open in Terminal carries on in the same shell.
            if let request = action.terminalRequest() {
                app.requestWindow(.terminal(request))
                action.window?.close()
                let carried = await terminalModel(for: request)
                _ = await wait(until: { carried?.view?.text.contains("quick action") == true })
                check(
                    "Open in Terminal carries on in the command's shell, with the command and what it printed on screen",
                    carried?.phase == .connected && carried?.view?.text.contains(quick.command) == true, carried?.view.map(screen) ?? "no view"
                )
                if let view = carried?.view {
                    await settle(600)
                    await typeLine("printf 'car%sied\\n' r", into: view)
                    check("…and takes what's typed next", await shows("carried", view), screen(view))
                }
                await close(carried?.window)
            } else {
                check("a finished quick action can be carried on in a terminal", false)
                await close(action.window)
            }
        } else {
            check("a quick action window opened", false)
        }

        // A quick action's window only shows: nothing typed there goes to the machine.
        let echoes = SSHSnippet(name: "Check: echoes", command: "printf 'rea%sy\\n' d; cat", isQuickAction: true)
        app.snippets.add(echoes)
        if case .output(let request) = TerminalWindows.window(toRun: echoes, on: nas), let action = await openQuickAction(request) {
            let ready = await wait(40, until: { action.view?.text.contains("ready") == true })
            if ready, let view = action.view {
                check("a quick action that's still running counts when quitting asks", app.busyTerminalCount == 1, "\(app.busyTerminalCount)")
                action.window?.makeFirstResponder(view)
                let before = view.text
                // Keys, then text as an input method or the emoji picker hands it over.
                for key in ["z", "q", "x"] { await typeKey(key, code: 6, in: action.window) }
                await typeKey("\r", code: 36, in: action.window)
                view.insertText("zqx", replacementRange: NSRange(location: NSNotFound, length: 0))
                await settle(700)
                check("nothing typed into a quick action's output reaches the machine", view.text == before)
                // Asked, not tried: trying would read the clipboard.
                let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
                check("…and Paste is off there", !view.validateUserInterfaceItem(paste))
                action.run?.stop()
                check("Stop ends a command that's still running", action.run?.state == .stopped, "\(String(describing: action.run?.state))")
            } else {
                check("a quick action that waits got as far as waiting", false)
            }
            await close(action.window)
        } else {
            check("a second quick action window opened", false)
        }

        // One that's only typed opens a terminal and types it there.
        let typed = SSHSnippet(name: "Check: only typed", command: "printf 'by %s\\n' hand", runImmediately: false, isQuickAction: true)
        if case .terminal(let request) = TerminalWindows.window(toRun: typed, on: web), let window = await openTerminal(request) {
            let atPrompt = await wait(20, until: { window.view?.text.contains(typed.command) == true })
            await settle(500)
            check(
                "a quick action that's only typed opens a terminal with it at the prompt",
                atPrompt && window.view?.text.contains("by hand") == false, window.view.map(screen) ?? "no view"
            )
            await typeKey("\r", code: 36, in: window.window)
            check("…for Return to run", await wait(until: { window.view?.text.contains("by hand") == true }))
            await close(window.window)
        } else {
            check("a quick action that's only typed opens a terminal", false)
        }

        await close(terminal.window)
        // A connection is kept for a while after its last use, in case it's wanted again.
        let closed = await wait(40, until: { self.app.pool.openConnectionCount == 0 })
        check("with the windows closed, their connections close too", closed, "\(app.pool.openConnectionCount) still open")
    }

    // MARK: Menu bar

    /// What a pretend `sudo` asks and is told, for the menu bar's model.
    private final class PasswordAsking {
        var answers: [String?] = []
        var asked: [String] = []
        var failures: [(title: String, problem: String?, output: String)] = []
    }

    /// Hands the menu bar's questions and failures to the check, until `done`.
    private func answeringMenuBar() -> (PasswordAsking, done: () -> Void) {
        let model = app.menuBar
        let asking = PasswordAsking()
        let askBefore = model.askForPassword
        let showBefore = model.showFailure
        model.askForPassword = { question in
            switch question {
            case .signIn(let machine, let refused): asking.asked.append("sign in to \(machine.name)\(refused ? " again" : "")")
            case .sudo(_, _, let wrongBefore): asking.asked.append(wrongBefore ? "sudo again" : "sudo")
            }
            let answer = asking.answers.isEmpty ? nil : asking.answers.removeFirst()
            return answer.map { MenuBarModel.PasswordAnswer(password: $0, remember: false) }
        }
        model.showFailure = { asking.failures.append(($0, $1, $2)) }
        return (asking, { model.askForPassword = askBefore; model.showFailure = showBefore })
    }

    /// Settings → Menu Bar, its editor, where the app shows itself, and
    /// scripts of yours run on this Mac. The scripts need the one that
    /// `scripts/mac.sh` puts in the scripts folder for the check (and
    /// removes after): the app can't put one there itself.
    private func menuBar(_ demo: DemoContent) async {
        let store = app.menuBarItems
        let model = app.menuBar
        check(
            "the demo has menu bar items of its own, apart from the real ones",
            store.items.map(\.title) == ["Keep Awake", "Restart the Web Server", "Disk Space on the NAS"],
            store.items.map(\.title).joined(separator: ", ")
        )

        // The tab in Settings, and the editor.
        let defaults = UserDefaults.standard
        let tabBefore = defaults.object(forKey: SettingsView.tabKey)
        cleanups.append { defaults.set(tabBefore, forKey: SettingsView.tabKey) }
        defaults.set(SettingsView.Tab.menuBar.rawValue, forKey: SettingsView.tabKey)
        app.requestWindow(.settings)
        await settle(1_000)
        picture("settings-menuBar")
        defaults.set(tabBefore, forKey: SettingsView.tabKey)
        if canSavePictures {
            await pictureAlone(MenuBarItemEditor(draft: MenuBarItemDraft(editing: store.items[0])), named: "menu-bar-editor", width: 520, height: 600)
        }

        // Which menus count as the menu bar's when they open.
        let ours = NSMenu()
        ours.addItem(withTitle: "Something", action: nil, keyEquivalent: "")
        ours.addItem(withTitle: MenuBarMenu.quitTitle, action: nil, keyEquivalent: "")
        let rightClick = NSMenu()
        rightClick.addItem(withTitle: "Rename", action: nil, keyEquivalent: "")
        let appMenu = NSApp.mainMenu?.items.first?.submenu
        check(
            "only the menu bar's own menu looks again at its switches when it opens",
            MenuBarMenu.isOurs(ours) && !MenuBarMenu.isOurs(rightClick) && appMenu.map(MenuBarMenu.isOurs) == false
        )

        // Where the app shows itself. It's the real setting, so put it back.
        let presence = app.presence
        let showInBefore = defaults.object(forKey: AppPresence.showInKey)
        let restore = {
            presence.showIn = (showInBefore as? String).flatMap(AppPresence.ShowIn.init) ?? .dock
            if showInBefore == nil { defaults.removeObject(forKey: AppPresence.showInKey) }
        }
        cleanups.append(restore)
        // An icon that's taken out is left with no height, or parked off the screen.
        func statusItemIsUp() -> Bool {
            NSApp.windows.contains {
                String(describing: type(of: $0)).contains("StatusBar") && $0.isVisible && $0.frame.height > 0 && $0.frame.minY >= 0
            }
        }
        presence.showIn = .dock
        await settle(600)
        let dockOnly = !statusItemIsUp() && NSApp.activationPolicy() == .regular
        presence.showIn = .both
        let both = await wait(5, until: { statusItemIsUp() }) && NSApp.activationPolicy() == .regular
        presence.showIn = .menuBar
        await settle(600)
        // A browser window is open, so the Dock icon (and the menus) stay.
        let menuBarOnly = statusItemIsUp() && NSApp.activationPolicy() == .regular
        restore()
        await settle(600)
        check("the Dock only has no icon in the menu bar", dockOnly)
        check("…both puts one there", both)
        check("…and with the menu bar only, the Dock icon stays while a window is open", menuBarOnly, "\(NSApp.activationPolicy().rawValue)")

        // A demo machine has nothing to run a command on. (With a server, it
        // does: see `menuBarCommands`.)
        let (asking, done) = answeringMenuBar()
        defer { done() }
        if DemoMode.terminalServer == nil {
            await model.perform(store.items[1])
            check(
                "an item on a demo machine says there's nothing to run it on",
                asking.failures.last?.problem?.contains("demo machines") == true && model.lastRun?.succeeded == false,
                asking.failures.last?.problem ?? "no failure shown"
            )
        }

        // A quick action, on a machine chosen for it.
        let snippets = app.snippets
        if var disk = snippets.quickActions.first(where: { $0.name == "Disk space" }) {
            let web = demo.machines[1]
            let item = MenuBarItem.quickAction(disk, on: web.id)
            store.add(item)
            check(
                "a quick action in the menu bar goes by its snippet's name, on the machine chosen",
                item.title == "Disk space" && item.quickAction?.command == "df -h" && item.place == .machine(web.id), item.title
            )
            let nameBefore = disk.name
            disk.name = "Disk space, renamed"
            snippets.update(disk)
            check("…and changing the snippet changes it", store.item(withID: item.id)?.title == "Disk space, renamed")
            disk.name = nameBefore
            snippets.update(disk)
            if canSavePictures {
                await pictureAlone(MenuBarQuickActionEditor(draft: MenuBarItemDraft(editing: item)), named: "menu-bar-quick-action", width: 460, height: 300)
            }
            snippets.setQuickAction(disk, false)
            check("one whose snippet is no longer a quick action is left out", store.item(withID: item.id)?.quickAction == nil)
            asking.failures = []
            await model.perform(item)
            check(
                "…and choosing it anyway says so",
                asking.failures.last?.problem?.contains("isn't a quick action any more") == true, asking.failures.last?.problem ?? "no failure shown"
            )
            snippets.setQuickAction(disk, true)
            store.delete(item)
        } else {
            check("the demo has a quick action called Disk space", false)
        }

        // Scripts of yours.
        let folder = MenuBarScripts.folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "none"
        let name = "unibrow-check.sh"
        guard MenuBarScripts.names().contains(name) else {
            note("skipped: scripts of yours, since the scripts folder (\(folder)) has no \(name) (scripts/mac.sh --check puts one there)")
            return
        }
        // The script keeps its switch in a file in the build folder, which
        // the app can't see: only the script's check says whether it's on.
        _ = await MenuBarScripts.run(name, arguments: ["off"])
        let toggle = MenuBarItem(name: "Check: switch", place: .script(name), kind: .toggle, run: "on", turnOff: "off", check: "status")
        store.add(toggle)
        await model.refresh(toggle)
        let startsOff = model.isOn[toggle.id] == false
        await model.perform(toggle)
        let turnedOn = model.isOn[toggle.id] == true && model.lastRun?.succeeded == true
        await model.perform(toggle)
        let turnedOff = model.isOn[toggle.id] == false
        check("a script's switch is off when its check fails", startsOff, "\(String(describing: model.isOn[toggle.id]))")
        check("…choosing it runs the script to turn on, and the check agrees", turnedOn)
        check("…and choosing it again turns it off", turnedOff, "\(String(describing: model.isOn[toggle.id]))")

        let words = await MenuBarScripts.run(name, arguments: ShellWords.split("echo 'two words' x"))
        check("a script gets its arguments as words", words.succeeded && words.output == "two words|x|\n", words.output)

        let breaks = MenuBarItem(name: "Check: fails", place: .script(name), run: "fail")
        await model.perform(breaks)
        let shown = asking.failures.last
        check(
            "a script that fails says how it ended and what it printed",
            shown?.title == "Check: fails" && shown?.problem == "It ended with exit code 4." && shown?.output.contains("broke on purpose") == true
                && model.lastRun?.succeeded == false,
            "\(shown?.problem ?? "nothing shown") \(shown?.output ?? "")"
        )
        let gone = await MenuBarScripts.run("not-there.sh", arguments: [])
        check("a script that isn't there says so", gone.exitCode == nil && gone.problem?.contains("isn't in the scripts folder") == true, gone.problem ?? "")
        let plain = await MenuBarScripts.run("unibrow-check-plain.sh", arguments: [])
        check("a script that isn't executable says how to fix it", plain.exitCode == nil && plain.problem?.contains("chmod +x") == true, plain.problem ?? "")

        // The reason scripts are run this way.
        let sudo = await MenuBarScripts.run(name, arguments: ["sudo"])
        check(
            "a script of yours can start sudo (one started by the app itself can't)",
            sudo.succeeded && sudo.output.contains("sudo ran") && !sudo.output.contains("not permitted"), sudo.output
        )
        store.delete(toggle)
    }

    /// Commands on a machine with the check's SSH server behind it: `sudo`
    /// asking for a password, a switch with a check, and a server whose key
    /// hasn't been trusted.
    private func menuBarCommands(on server: DemoMode.TerminalServer, _ demo: DemoContent) async {
        let store = app.menuBarItems
        let model = app.menuBar
        let nas = demo.machines[0]
        let (asking, done) = answeringMenuBar()
        defer { done() }
        // Stands in for sudo, which the account running the check may not have.
        let pretendSudo = """
            sh -c 'i=0; while [ $i -lt 3 ]; do i=$((i+1)); stty -echo; printf %s "$SUDO_PROMPT"; read -r p; stty echo; echo; \\
            if [ "$p" = hunter2 ]; then echo granted; exit 0; fi; echo "Sorry, try again."; done; exit 1'
            """
        let sudo = MenuBarItem(name: "Check: sudo", place: .machine(nas.id), run: pretendSudo)
        store.add(sudo)
        defer { store.delete(sudo) }

        // A quick action runs its snippet's command on the machine chosen.
        let quick = SSHSnippet(name: "Check: menu bar quick action", command: "printf 'menu%sbar\\n' -; exit 5", isQuickAction: true)
        app.snippets.add(quick)
        let quickItem = MenuBarItem.quickAction(quick, on: nas.id)
        store.add(quickItem)
        asking.failures = []
        await model.perform(quickItem)
        check(
            "a quick action in the menu bar runs quietly on its machine, and shows what it printed when it fails",
            model.lastRun?.title == quick.name && model.lastRun?.succeeded == false
                && asking.failures.last?.output.contains("menu-bar") == true && asking.failures.last?.problem?.contains("exit code 5") == true,
            asking.failures.last.map { "\($0.problem ?? "") / \($0.output)" } ?? "no failure shown"
        )
        store.delete(quickItem)
        app.snippets.delete(quick)
        asking.failures = []

        asking.answers = ["wrong", "hunter2"]
        await model.perform(sudo)
        check(
            "sudo on a machine asks for its password, again when it's wrong, and then runs",
            asking.asked == ["sudo", "sudo again"] && model.lastRun?.title == "Check: sudo" && model.lastRun?.succeeded == true
                && asking.failures.isEmpty,
            "asked \(asking.asked), \(asking.failures.map { $0.problem ?? $0.output })"
        )

        asking.asked = []
        asking.answers = []
        let lastBefore = model.lastRun
        await model.perform(sudo)
        check(
            "cancelling the password stops it without a word",
            asking.asked == ["sudo"] && asking.failures.isEmpty && model.lastRun == lastBefore && !model.running.contains(sudo.id),
            "asked \(asking.asked), \(asking.failures.count) failures shown"
        )

        // A switch, kept as a file in the server's home for the check.
        let toggle = MenuBarItem(
            name: "Check: machine switch", place: .machine(nas.id), kind: .toggle,
            run: "touch \"$HOME/unibrow-switch\"", turnOff: "rm -f \"$HOME/unibrow-switch\"", check: "test -f \"$HOME/unibrow-switch\""
        )
        store.add(toggle)
        defer { store.delete(toggle) }
        await model.refresh(toggle)
        let startsOff = model.isOn[toggle.id] == false
        await model.perform(toggle)
        let turnedOn = model.isOn[toggle.id] == true
        await model.perform(toggle)
        let turnedOff = model.isOn[toggle.id] == false
        check("a machine's switch follows its check, on and off", startsOff && turnedOn && turnedOff, "\(startsOff) \(turnedOn) \(turnedOff)")

        // A check that would want a password asks nothing, and knows nothing.
        asking.asked = []
        let asksToCheck = MenuBarItem(name: "Check: asks", place: .machine(nas.id), kind: .toggle, run: "true", turnOff: "true", check: pretendSudo)
        store.add(asksToCheck)
        defer { store.delete(asksToCheck) }
        await model.refresh(asksToCheck)
        check("a check that wants a password asks nothing", asking.asked.isEmpty && model.isOn[asksToCheck.id] == nil, "asked \(asking.asked)")

        // There's no window to show a new key in, so it's turned down. A
        // connection that's still open was checked when it opened.
        _ = await wait(40, until: { self.app.pool.openConnectionCount == 0 })
        let key = SSHKnownHostsStore.knownKey(host: "127.0.0.1", port: server.port)
        SSHKnownHostsStore.forget(host: "127.0.0.1", port: server.port)
        let plain = MenuBarItem(name: "Check: new key", place: .machine(nas.id), run: "true")
        await model.perform(plain)
        if let key { SSHKnownHostsStore.trust(key, host: "127.0.0.1", port: server.port) }
        check(
            "a machine whose key hasn't been trusted is turned down, with what to do",
            asking.failures.last?.problem?.contains("hasn't been told to trust") == true,
            asking.failures.last?.problem ?? "no failure shown"
        )
    }

    /// A machine's terminal as a row of the sidebar, which opens a tab of
    /// its own; a place chosen in a terminal tab, which does too; and the
    /// pane under a tab's files (⌘J): kept while another machine's files
    /// show, hidden and shown again, moved out to a tab as it is, and gone
    /// when its shell ends. With a server they're real shells (its key
    /// trusted by `shells`); without one, they say there's nothing to
    /// connect to.
    private func terminalInSidebar(_ browser: BrowserModel, _ demo: DemoContent) async {
        let nas = demo.machines[0], web = demo.machines[1]
        let hasServer = DemoMode.terminalServer != nil
        let sftp = nas.placeID(of: .sftp(startFolder: nil))
        let sftpItem = SidebarItem.place(machineID: nas.id, placeID: sftp)
        browser.sidebarSelection = sftpItem
        _ = await wait(until: { browser.phase == .loaded && browser.location?.placeID == sftp && !browser.isListing })
        await go("/home/sam/docker", browser)
        browser.window?.orderFront(nil)

        // The Terminal row, chosen in a tab showing files: a new tab.
        let before = Set(app.terminals.allObjects.map(ObjectIdentifier.init))
        browser.sidebarSelection = .terminal(machineID: nas.id)
        var tab: TerminalModel?
        _ = await wait(until: {
            tab = self.app.terminals.allObjects.first { !before.contains(ObjectIdentifier($0)) && $0.window != nil }
            return tab != nil
        })
        guard let tab else { return check("a machine's Terminal row opens a terminal", false) }
        let joined = tab.window.map { browser.window?.tabbedWindows?.contains($0) == true } == true
        _ = await wait(until: { browser.sidebarSelection == sftpItem })
        check(
            "a machine's Terminal row opens its terminal in a new tab, and the tab with the files stays as it was",
            joined && tab.window !== browser.window && browser.shownTerminal == nil && browser.location?.path == "/home/sam/docker"
                && browser.sidebarSelection == sftpItem,
            "\(browser.window?.tabbedWindows?.count ?? 0) tabs, files tab selects \(String(describing: browser.sidebarSelection))"
        )
        if hasServer {
            let went = await wait(20, until: { tab.phase == .connected && tab.view?.text.contains("cd '/home/sam/docker'") == true })
            check("…and it starts in the folder the files were in", went, tab.view.map(screen) ?? "\(tab.phase)")
        }
        await settle(600)
        picture("sidebar-terminal")

        // A place chosen in the terminal tab: a tab of files next to it.
        if let tabModel = app.browsers.allObjects.first(where: { $0.window === tab.window }) {
            let browsersBefore = Set(app.browsers.allObjects.map(ObjectIdentifier.init))
            tab.window?.orderFront(nil)
            tabModel.sidebarSelection = sftpItem
            var files: BrowserModel?
            _ = await wait(until: {
                files = self.app.browsers.allObjects.first { !browsersBefore.contains(ObjectIdentifier($0)) && $0.location?.placeID == sftp && $0.window != nil }
                return files != nil
            })
            _ = await wait(until: { tabModel.sidebarSelection == .terminal(machineID: nas.id) })
            check(
                "a place chosen in a terminal tab opens in a tab of files, and the terminal stays",
                files != nil && tabModel.shownTerminal === tab && tabModel.location == nil && tabModel.sidebarSelection == .terminal(machineID: nas.id),
                "selects \(String(describing: tabModel.sidebarSelection))"
            )
            await close(files?.window)
        } else {
            check("the terminal tab has a browser window of its own", false)
        }
        await close(tab.window)

        // An empty tab shows a terminal itself, as Open in New Tab does.
        let opened = Set(app.terminals.allObjects.map(ObjectIdentifier.init))
        browser.window?.orderFront(nil)
        app.requestWindow(.tab(.item(.terminal(machineID: nas.id))))
        var own: TerminalModel?
        _ = await wait(until: {
            own = self.app.terminals.allObjects.first { !opened.contains(ObjectIdentifier($0)) && $0.window != nil }
            return own != nil
        })
        let ownModel = app.browsers.allObjects.first { $0.window != nil && $0.window === own?.window }
        check(
            "a tab with nothing in it yet shows the terminal itself",
            own != nil && ownModel?.shownTerminal === own && ownModel?.sidebarSelection == .terminal(machineID: nas.id)
        )
        await close(own?.window)

        // The pane: ⌘J.
        browser.window?.orderFront(nil)
        check("a tab showing a machine's files can have a pane with a shell", browser.canShowPane && browser.paneTerminal == nil)
        browser.togglePane()
        guard let pane = browser.paneTerminal else { return check("⌘J shows a pane under the files", false) }
        check(
            "⌘J shows a pane under the files with a shell on their machine, and the files stay",
            pane.request.machineID == nas.id && pane.window === browser.window && browser.shownTerminal == nil && browser.location?.path == "/home/sam/docker"
        )
        if hasServer {
            let ready = await wait(20, until: { pane.phase == .connected && pane.view?.text.contains("cd '/home/sam/docker'") == true })
            check("…which starts in the folder that's open", ready, pane.view.map(screen) ?? "\(pane.phase)")
            if ready, let view = pane.view {
                _ = await wait(3, until: { browser.window?.firstResponder === view })
                _ = await wait(3, until: { browser.keyboardTerminal === pane })
                check(
                    "…and takes the keyboard, so the file commands are off while it has it",
                    browser.window?.firstResponder === view && browser.keyboardTerminal === pane
                )
                await settle(1_000)
                await typeLine("printf 'pa%sne\\n' -", into: view)
                check("what's typed in the pane reaches the shell", await shows("pa-ne", view), screen(view))
                await go("/home/sam", browser)
                browser.paneGoToFolder()
                check("Go to This Folder types the way to the folder showing", await shows("cd '/home/sam'", view), screen(view))
            }
        } else {
            _ = await wait(until: { if case .unavailable = pane.phase { true } else { false } })
            check("…which says when there's nothing to connect to", { if case .unavailable = pane.phase { true } else { false } }(), "\(pane.phase)")
        }
        await settle(600)
        picture("terminal-pane")

        // Another machine's files, and back.
        let webItem = SidebarItem.place(machineID: web.id, placeID: web.placeID(of: web.places[0]))
        browser.sidebarSelection = webItem
        _ = await wait(until: { browser.location?.machineID == web.id && browser.phase == .loaded })
        check(
            "going to another machine's files hides the pane and keeps its shell",
            browser.paneTerminal == nil && browser.terminal(on: nas.id) === pane && browser.keyboardTerminal == nil && (!hasServer || pane.phase == .connected)
        )
        browser.sidebarSelection = sftpItem
        _ = await wait(until: { browser.location?.placeID == sftp && browser.phase == .loaded })
        let kept = !hasServer || pane.view?.text.contains("pa-ne") == true
        _ = await wait(until: { browser.paneTerminal != nil })
        await settle(400)
        check(
            "coming back shows the same shell, with what was on its screen, and leaves the keyboard with the files",
            browser.paneTerminal === pane && kept && browser.keyboardTerminal == nil,
            "keyboard with \(browser.keyboardTerminal == nil ? "the files" : "the pane")"
        )

        // Hidden and shown again.
        browser.togglePane()
        check("⌘J again hides it and keeps the shell", browser.paneTerminal == nil && browser.terminal(on: nas.id) === pane)
        browser.togglePane()
        check("…and once more shows the same one", browser.paneTerminal === pane)

        // Moved out to a tab of its own.
        let view = pane.view
        browser.movePaneToNewTab()
        let moved = await wait(until: { pane.window != nil && pane.window !== browser.window })
        let movedModel = app.browsers.allObjects.first { $0.window != nil && $0.window === pane.window }
        check(
            "Move to New Tab takes the same shell to a tab of its own, next to the files",
            moved && movedModel?.shownTerminal === pane && browser.paneTerminal == nil && browser.terminal(on: nas.id) == nil
                && pane.window.map { browser.window?.tabbedWindows?.contains($0) == true } == true
        )
        if hasServer, let view {
            check(
                "…with the same view and what was on its screen, still connected",
                pane.view === view && view.text.contains("pa-ne") && pane.phase == .connected, screen(view)
            )
            await settle(600)
            await typeLine("printf 'mov%sed\\n' -", into: view)
            check("…and it still takes what's typed", await shows("mov-ed", view), screen(view))
        }
        await settle(400)
        picture("terminal-pane-moved")
        await close(pane.window)

        // A pane whose shell ends by itself goes with it.
        browser.window?.orderFront(nil)
        browser.togglePane()
        if let second = browser.paneTerminal, second !== pane {
            if hasServer, await wait(20, until: { second.phase == .connected && second.view != nil }), let view = second.view {
                await settle(1_000)
                await typeLine("exit", into: view)
                check("a pane whose shell exits closes", await wait(until: { browser.paneTerminal == nil && browser.terminal(on: nas.id) == nil }))
            } else {
                browser.closePaneShell()
                check("closing the pane's shell closes the pane", browser.paneTerminal == nil && browser.terminal(on: nas.id) == nil)
            }
        } else {
            check("⌘J after a move opens a new shell in the pane", false)
        }
        await settle(300)
    }

    // MARK: Terminal helpers

    /// Asks for a terminal window and waits for it.
    private func openTerminal(_ request: TerminalRequest) async -> TerminalModel? {
        app.requestWindow(.terminal(request))
        return await terminalModel(for: request)
    }

    private func terminalModel(for request: TerminalRequest) async -> TerminalModel? {
        var found: TerminalModel?
        _ = await wait(until: {
            found = self.app.terminals.allObjects.first { $0.request == request && $0.window != nil }
            return found != nil
        })
        return found
    }

    private func openQuickAction(_ request: QuickActionRequest) async -> QuickActionModel? {
        app.requestWindow(.quickAction(request))
        var found: QuickActionModel?
        _ = await wait(until: {
            found = self.app.quickActions.allObjects.first { $0.request == request && $0.window != nil }
            return found != nil
        })
        return found
    }

    private func close(_ window: NSWindow?) async {
        window?.close()
        await settle(400)
    }

    /// Types a line at the terminal's prompt: the text the way the keyboard
    /// hands it over once a key has been worked out, then a real Return.
    private func typeLine(_ line: String, into view: TerminalView) async {
        view.insertText(line, replacementRange: NSRange(location: NSNotFound, length: 0))
        await typeKey("\r", code: 36, in: view.window)
    }

    private func shows(_ text: String, _ view: TerminalView) async -> Bool {
        await wait(until: { view.text.contains(text) })
    }

    /// The end of what's on a terminal's screen, for a failed check. The
    /// prompt has this Mac's name and whose account it is, which are left out.
    private func screen(_ view: TerminalView) -> String {
        var text = view.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = ProcessInfo.processInfo.hostName.components(separatedBy: ".").first ?? ""
        for name in [NSUserName(), host] where !name.isEmpty {
            text = text.replacingOccurrences(of: name, with: "…")
        }
        return "…" + String(text.suffix(300)).replacingOccurrences(of: "\n", with: " ⏎ ")
    }

    /// A picture of a view in a window of its own, for one that only ever
    /// appears as a sheet.
    private func pictureAlone(_ view: some View, named name: String, width: CGFloat, height: CGFloat) async {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = name
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.stores(app))
        window.alphaValue = 0
        window.orderBack(nil)
        await settle(900)
        picture(name)
        window.orderOut(nil)
    }

    private func otherWindows() async {
        app.requestWindow(.settings)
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
        await press(title, in: model.window)
    }

    private func press(_ title: String, in window: NSWindow?) async -> Bool {
        guard await wait(until: { window?.attachedSheet != nil }), let sheet = window?.attachedSheet else { return false }
        await settle(250)
        guard let button = Self.buttons(in: sheet.contentView).first(where: { $0.title == title }) else {
            note("     (no “\(title)” button: \(Self.buttons(in: sheet.contentView).map(\.title)))")
            window?.endSheet(sheet, returnCode: .cancel)
            return false
        }
        button.performClick(nil)
        return await wait(until: { window?.attachedSheet == nil })
    }

    /// Types a key into a window, as the keyboard would: by way of the app,
    /// so whatever watches the keys on their way to a window sees these too.
    private func typeKey(_ characters: String, code: UInt16, in window: NSWindow?) async {
        guard let window else { return }
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { return }
            NSApp.sendEvent(event)
        }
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
    /// the check runs. They're still drawn, so pictures of them work. They
    /// float above other apps' windows, unseen: a terminal stops drawing in a
    /// window the Mac counts as covered, and its picture would be of old text.
    private func hideWindows() {
        for window in NSApp.windows where window.alphaValue != 0 {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            if window.level == .normal { window.level = .floating }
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
            fillBehindTerminals(in: view, on: bitmap)
            var title = window.sheetParent != nil ? "sheet" : (window.title.isEmpty ? "window" : window.title)
            title = title.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
            taken[title, default: 0] += 1
            let suffix = taken[title] == 1 ? "" : "-\(taken[title] ?? 0)"
            let file = String(format: "%02d-%@-%@%@.png", pictures, name, title, suffix)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(file))
        }
    }

    /// A terminal's background is its layer's color, which a picture taken
    /// this way leaves out: the text would be on nothing. Paints it in behind.
    private func fillBehindTerminals(in view: NSView, on bitmap: NSBitmapImageRep) {
        let terminals = Self.terminals(in: view)
        guard !terminals.isEmpty, let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for terminal in terminals {
            var frame = terminal.convert(terminal.bounds, to: view)
            if view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
            terminal.nativeBackgroundColor.setFill()
            frame.fill(using: .destinationOver)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func terminals(in view: NSView) -> [TerminalView] {
        view.subviews.flatMap { subview in
            (subview as? TerminalView).map { [$0] } ?? terminals(in: subview)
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
