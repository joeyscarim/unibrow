import AppKit
import Foundation

/// Made-up machines whose places are folders in the app's temporary space, so
/// the windows can be tried without a server. Only debug builds ever make
/// one, when launched with `-UnibrowDemo YES` (see `DemoMode`).
@MainActor
final class DemoContent {
    let machines: [Machine]
    /// The folder holding all of it.
    let root: URL
    /// The folder standing in for each place, by place ID, and where browsing
    /// starts in it.
    private let places: [String: (folder: URL, start: String)]
    /// Made-up snippets, kept in a place of their own: the real ones are
    /// never read or changed.
    let snippets: SSHSnippetsStore
    /// Made-up menu bar items, kept apart in the same way.
    let menuBarItems: MenuBarItemsStore
    let menuBarDefaults: UserDefaults
    #if DEBUG
    /// Stands in for the machines' SSH, so one can "send" to another.
    private let shells: MadeUpMachines
    #endif

    init() throws {
        let root = TemporaryFiles.demo
        self.root = root

        let media = SMBShare(id: Self.id(11), name: "Media")
        let documents = SMBShare(id: Self.id(12), name: "Documents")
        let nas = Machine(
            id: Self.id(1),
            name: "Attic NAS",
            icon: .logo(.linux, color: .teal),
            addresses: ["nas.local", "100.64.0.12"],
            smb: SMBService(username: "sam", shares: [media, documents]),
            ssh: SSHService(username: "sam")
        )
        let web = Machine(
            id: Self.id(2),
            name: "Web Server",
            icon: .logo(.terminal, color: .indigo),
            addresses: ["web.example.com"],
            ssh: SSHService(port: 2222, username: "deploy", startFolder: "/var/www")
        )
        let home = SMBShare(id: Self.id(13), name: "sam")
        let mini = Machine(
            id: Self.id(3),
            name: "Mac mini",
            icon: .logo(.apple, color: .gray),
            addresses: ["mini.local"],
            smb: SMBService(username: "sam", shares: [home])
        )
        machines = [nas, web, mini]
        snippets = try Self.makeSnippets(nas: nas, web: web)
        (menuBarItems, menuBarDefaults) = try Self.makeMenuBarItems(nas: nas, web: web)
        #if DEBUG
        let madeUp = try MadeUpMachines(in: root.appendingPathComponent("machines"))
        for machine in [nas, web, mini] where machine.ssh != nil {
            madeUp.home(of: machine.host)
        }
        shells = madeUp
        #endif

        var made: [String: (folder: URL, start: String)] = [:]
        made[media.id.uuidString] = (try Self.makeMedia(in: root.appendingPathComponent("media")), "/")
        made[documents.id.uuidString] = (try Self.makeDocuments(in: root.appendingPathComponent("documents")), "/")
        made[nas.placeID(of: .sftp(startFolder: nil))] = (try Self.makeLinuxHome(in: root.appendingPathComponent("nas")), "/home/sam")
        made[web.placeID(of: .sftp(startFolder: nil))] = (try Self.makeWebServer(in: root.appendingPathComponent("web")), "/var/www")
        made[home.id.uuidString] = (try Self.makeMacHome(in: root.appendingPathComponent("mini")), "/")
        places = made
    }

    func machine(withID id: UUID) -> Machine? {
        machines.first { $0.id == id }
    }

    /// The folder on this Mac standing in for a place.
    func folder(for place: MachinePlace, on machine: Machine) -> URL? {
        places[machine.placeID(of: place)]?.folder
    }

    /// The machine's shell, for copies it does itself: `sh` on this Mac,
    /// with a home folder made up for it. nil for a machine without SSH.
    func shell(for machine: Machine) -> ShellConnector? {
        #if DEBUG
        guard machine.ssh != nil else { return nil }
        return shells.shell(at: machine.host, name: machine.name, key: machine.id.uuidString)
        #else
        return nil
        #endif
    }

    #if DEBUG
    /// Slows what one machine sends another to a crawl, so a copy can be
    /// caught half-way.
    func setSlow(_ slow: Bool) {
        shells.setSlow(slow)
    }

    /// The home folder made up for a machine with SSH.
    func home(of machine: Machine) -> URL {
        shells.home(of: machine.host)
    }
    #endif

    /// "Connects" to a place: opens its folder.
    func session(for place: MachinePlace, on machine: Machine) throws -> PlaceSession {
        let placeID = machine.placeID(of: place)
        guard let made = places[placeID] else { throw PlaceError.notSetUp }
        let isShare: Bool = if case .share = place { true } else { false }
        return PlaceSession(
            machineID: machine.id,
            machineName: machine.name,
            placeID: placeID,
            placeTitle: place.title,
            isShare: isShare,
            fileSystem: LocalFileSystem(rootURL: made.folder),
            startPath: made.start,
            address: machine.displayAddress,
            connector: .localFolder(made.folder, name: machine.name)
        )
    }

    private static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "DE300000-0000-4000-8000-%012d", number)) ?? UUID()
    }

    /// A few snippets and folders, started afresh each time.
    private static func makeSnippets(nas: Machine, web: Machine) throws -> SSHSnippetsStore {
        let suite = (Bundle.main.bundleIdentifier ?? "unibrow") + ".demo"
        guard let defaults = UserDefaults(suiteName: suite) else { throw PlaceError.notSetUp }
        defaults.removePersistentDomain(forName: suite)

        let store = SSHSnippetsStore(defaults: defaults)
        let onNAS = store.addFolder(named: "Attic NAS", emoji: "🐧", machineID: nas.id)
        let onWeb = store.addFolder(named: "Web Server", emoji: "🌐", machineID: web.id)
        let docker = store.addFolder(named: "Docker", emoji: "🐳")
        store.add(SSHSnippet(name: "Disk space", command: "df -h", isQuickAction: true))
        store.add(SSHSnippet(name: "Who's signed in", command: "who"))
        store.add(SSHSnippet(name: "Back up the media", command: "./backup.sh", folderID: onNAS.id, isQuickAction: true))
        store.add(SSHSnippet(name: "Follow the log", command: "tail -f /var/log/syslog", folderID: onNAS.id))
        store.add(SSHSnippet(name: "Deploy", command: "cd /var/www && ./deploy.sh", folderID: onWeb.id, isQuickAction: true))
        store.add(SSHSnippet(name: "Edit the nginx settings", command: "sudo nano /etc/nginx/nginx.conf", runImmediately: false, folderID: onWeb.id))
        store.add(SSHSnippet(name: "What's running", command: "docker ps", folderID: docker.id, isQuickAction: true))
        store.add(SSHSnippet(name: "Update everything", command: "docker compose pull\ndocker compose up -d", folderID: docker.id))
        return store
    }

    /// A few menu bar items, started afresh each time.
    private static func makeMenuBarItems(nas: Machine, web: Machine) throws -> (MenuBarItemsStore, UserDefaults) {
        let suite = (Bundle.main.bundleIdentifier ?? "unibrow") + ".demo-menu-bar"
        guard let defaults = UserDefaults(suiteName: suite) else { throw PlaceError.notSetUp }
        defaults.removePersistentDomain(forName: suite)

        let store = MenuBarItemsStore(defaults: defaults)
        store.add(MenuBarItem(name: "Keep Awake", place: .script("sleep.sh"), kind: .toggle, run: "on", turnOff: "off", check: "status"))
        store.add(MenuBarItem(name: "Restart the Web Server", place: .machine(web.id), run: "sudo systemctl restart nginx"))
        store.add(MenuBarItem(name: "Disk Space on the NAS", place: .machine(nas.id), run: "df -h"))
        return (store, defaults)
    }

    // MARK: - What's on each machine

    private static func makeMedia(in folder: URL) throws -> URL {
        var tree = try Tree(folder)
        try tree.text("Read me.txt", "Movies and music live here.\nPhotos are sorted by trip.\n")
        try tree.text(".sync-state", "last-run=ok\n")
        try tree.blank("Movies/Big Buck Bunny.mp4", megabytes: 158.3)
        try tree.blank("Movies/Sintel.mkv", megabytes: 412.7)
        try tree.blank("Movies/Tears of Steel.mov", megabytes: 734.1)
        try tree.text("Movies/Sintel.srt", "1\n00:00:01,000 --> 00:00:04,000\nThis blade has a dark past.\n")
        for (index, name) in ["01 Opening.mp3", "02 Low Tide.mp3", "03 Kites.mp3", "04 Harbour Lights.mp3"].enumerated() {
            try tree.blank("Music/Coastlines/\(name)", megabytes: 4.2 + Double(index) * 1.7)
        }
        try tree.picture("Music/Coastlines/cover.png", hue: 0.55)
        for index in 0..<9 {
            try tree.picture("Photos/IMG_\(2041 + index).png", hue: Double(index) / 9)
        }
        try tree.text("Photos/Trip notes.txt", "Day 1: ferry at nine.\nDay 2: the long walk.\nDay 3: rain, museum.\n")
        try tree.folder("Photos/To sort")
        try tree.blank("Backups/laptop-2026-11.dmg", megabytes: 9_200)
        try tree.blank("Backups/phone.tar.gz", megabytes: 96.4)
        tree.finish()
        return folder
    }

    private static func makeDocuments(in folder: URL) throws -> URL {
        var tree = try Tree(folder)
        try tree.text("Budget.csv", "Month,Rent,Food,Other\nJanuary,1200,410,230\nFebruary,1200,385,190\n")
        try tree.text("Meeting notes.md", "# Notes\n\n- Order the new drive\n- Renew the domain\n")
        try tree.text("todo.txt", "water the plants\ncall the plumber\n")
        try tree.text("Résumé.txt", "Sam Example\nKeeps the servers running.\n")
        try tree.text("config.json", "{\n  \"theme\": \"paper\",\n  \"autosave\": true\n}\n")
        for month in ["January", "February", "March"] {
            try tree.text("Invoices/2026/\(month).txt", "Invoice for \(month)\nTotal: 240.00\n")
        }
        try tree.text("Recipes/Flatbread.md", "# Flatbread\n\nFlour, water, salt, a hot pan.\n")
        try tree.picture("Recipes/Flatbread.png", hue: 0.09)
        try tree.folder("Empty folder")
        tree.finish()
        return folder
    }

    private static func makeLinuxHome(in folder: URL) throws -> URL {
        var tree = try Tree(folder)
        try tree.text("etc/hostname", "nas\n")
        try tree.text("etc/hosts", "127.0.0.1 localhost\n")
        try tree.text("var/log/syslog", "nas systemd[1]: Started Daily Cleanup of Temporary Directories.\n")
        try tree.text("home/sam/.bashrc", "export EDITOR=nano\nalias ll='ls -la'\n")
        try tree.text("home/sam/.profile", "# ~/.profile\n")
        try tree.text("home/sam/backup.sh", "#!/bin/sh\nrsync -a /srv/media /mnt/backup\n")
        try tree.text("home/sam/notes.md", "# NAS notes\n\nDrives were swapped in March.\n")
        try tree.text("home/sam/docker/compose.yaml", "services:\n  jellyfin:\n    image: jellyfin/jellyfin\n")
        try tree.text("home/sam/docker/.env", "TZ=Europe/London\n")
        try tree.blank("home/sam/downloads/ubuntu-26.04-live-server.iso", megabytes: 2_210)
        tree.finish()
        return folder
    }

    private static func makeWebServer(in folder: URL) throws -> URL {
        var tree = try Tree(folder)
        try tree.text("etc/nginx/nginx.conf", "worker_processes auto;\nevents { worker_connections 1024; }\n")
        try tree.text("home/deploy/.bashrc", "export PATH=\"$HOME/bin:$PATH\"\n")
        try tree.text("var/www/index.html", "<!doctype html>\n<title>Hello</title>\n<h1>It works</h1>\n")
        try tree.text("var/www/robots.txt", "User-agent: *\nAllow: /\n")
        try tree.text("var/www/.htaccess", "Options -Indexes\n")
        try tree.text("var/www/css/site.css", "body { font: 16px/1.5 system-ui; margin: 3rem; }\n")
        try tree.text("var/www/js/app.js", "document.title = 'Hello';\n")
        try tree.picture("var/www/images/logo.png", hue: 0.33)
        try tree.picture("var/www/images/banner.png", hue: 0.7)
        try tree.text("var/www/deploy.sh", "#!/bin/sh\nset -e\ngit pull\nsystemctl reload nginx\n")
        tree.finish()
        return folder
    }

    private static func makeMacHome(in folder: URL) throws -> URL {
        var tree = try Tree(folder)
        try tree.folder("Desktop")
        try tree.text("Documents/Lease.txt", "Twelve months from the first of May.\n")
        try tree.blank("Downloads/Installer.pkg", megabytes: 61.5)
        try tree.picture("Pictures/Garden.png", hue: 0.3)
        try tree.picture("Pictures/Harbour.png", hue: 0.58)
        tree.finish()
        return folder
    }
}

/// Fills a folder with sample files, each a bit older than the one before so
/// the dates in the list vary.
private struct Tree {
    let root: URL
    private var made = 0
    /// Every folder made, as a path from the root.
    private var folders: Set<String> = []

    init(_ root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    mutating func folder(_ path: String) throws {
        let names = path.split(separator: "/")
        guard !names.isEmpty else { return }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(path, isDirectory: true), withIntermediateDirectories: true)
        for count in 1...names.count {
            folders.insert(names.prefix(count).joined(separator: "/"))
        }
    }

    mutating func file(_ path: String, _ contents: Data) throws {
        let url = try place(path)
        try contents.write(to: url)
        stamp(url)
    }

    mutating func text(_ path: String, _ contents: String) throws {
        try file(path, Data(contents.utf8))
    }

    /// A file that's the size asked for but takes no room on the disk.
    mutating func blank(_ path: String, megabytes: Double) throws {
        let url = try place(path)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(megabytes * 1_048_576))
        try handle.close()
        stamp(url)
    }

    mutating func picture(_ path: String, hue: Double) throws {
        try file(path, Self.picture(hue: hue))
    }

    /// Gives the folders dates too. Last, since making a file changes its
    /// folder's date.
    mutating func finish() {
        for folder in folders.sorted(by: { $0.count > $1.count }) {
            stamp(root.appendingPathComponent(folder, isDirectory: true))
        }
    }

    private mutating func place(_ path: String) throws -> URL {
        try folder((path as NSString).deletingLastPathComponent)
        return root.appendingPathComponent(path)
    }

    private mutating func stamp(_ url: URL) {
        made += 1
        let age = Double(made) * 31_000 + Double((made * 7_919) % 50_000)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
    }

    private static func picture(hue: Double) -> Data {
        let width = 720, height = 480
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return Data() }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let start = NSColor(hue: hue, saturation: 0.5, brightness: 0.96, alpha: 1)
        let end = NSColor(hue: (hue + 0.13).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.55, alpha: 1)
        NSGradient(starting: start, ending: end)?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 55)
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: Double(width) * 0.62, y: Double(height) * 0.58, width: 96, height: 96)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:]) ?? Data()
    }
}
