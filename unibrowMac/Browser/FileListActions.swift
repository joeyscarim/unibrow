import AppKit
import UniformTypeIdentifiers

/// What the list and the icon view do the same way: dragging files out to
/// Finder, taking drops, and the right-click menu.
@MainActor
final class FileListActions: NSObject, NSFilePromiseProviderDelegate {
    /// Rides along on a drag that starts in a window's files, so a drop back
    /// onto a folder there is known to be a move on the server.
    static let entryType = NSPasteboard.PasteboardType("com.joeyscarim.unibrow.entry-path")
    /// What either view takes dropped on it.
    static let droppedTypes: [NSPasteboard.PasteboardType] = [.fileURL, entryType]

    let model: BrowserModel

    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "unibrow.file-promises"
        return queue
    }()

    init(model: BrowserModel) {
        self.model = model
    }

    // MARK: Dragging out

    /// What's put on the pasteboard for one thing dragged out: a promise to
    /// download it wherever it's dropped.
    func pasteboardWriter(for entry: RemoteFileEntry) -> NSPasteboardWriting? {
        guard let session = model.session, !entry.isSpecial else { return nil }
        let type: UTType = entry.isDirectory ? .folder : (FileKinds.type(for: MediaFileTypes.fileExtension(entry.name)) ?? .data)
        let provider = EntryPromiseProvider(fileType: type.identifier, delegate: self)
        provider.entryPath = entry.path
        provider.userInfo = PromisedEntry(path: entry.path, name: entry.name, connector: session.connector)
        return provider
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? PromisedEntry)?.name ?? "Download"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        promiseQueue
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        nonisolated(unsafe) let finish = completionHandler
        guard let promised = filePromiseProvider.userInfo as? PromisedEntry else {
            finish(CocoaError(.fileNoSuchFile))
            return
        }
        Task { @MainActor [weak self] in
            guard let self else {
                finish(CancellationError())
                return
            }
            do {
                try await self.model.downloadForDrag(promised, to: url)
                finish(nil)
            } catch {
                finish(error)
            }
        }
    }

    // MARK: Dropping in

    /// The things being dragged, when the drag started in this same view.
    func draggedEntries(_ info: NSDraggingInfo, among entries: [RemoteFileEntry]) -> [RemoteFileEntry] {
        let paths = Set(info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: Self.entryType) } ?? [])
        return entries.filter { paths.contains($0.path) }
    }

    /// What a drop would do. From the same view it's a move, and only onto a
    /// folder. From Finder it's an upload, into the folder under the pointer
    /// or else the one that's open.
    func dropOperation(
        _ info: NSDraggingInfo,
        onto folder: RemoteFileEntry?,
        fromHere: Bool,
        among entries: [RemoteFileEntry]
    ) -> NSDragOperation {
        guard model.isBrowsing else { return [] }
        if fromHere {
            guard let folder else { return [] }
            let moving = draggedEntries(info, among: entries)
            let wouldLoop = moving.contains { $0.path == folder.path || ($0.isDirectory && RemotePath.isInside(folder.path, folder: $0.path)) }
            return moving.isEmpty || wouldLoop ? [] : .move
        }
        guard info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else {
            return []
        }
        return .copy
    }

    /// Does the drop: a move on the server, or an upload.
    func acceptDrop(
        _ info: NSDraggingInfo,
        onto folder: RemoteFileEntry?,
        fromHere: Bool,
        among entries: [RemoteFileEntry]
    ) -> Bool {
        if fromHere {
            let moving = draggedEntries(info, among: entries)
            guard let folder, !moving.isEmpty else { return false }
            model.move(moving, into: folder.path)
            return true
        }
        guard let target = folder?.path ?? model.location?.path,
              let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return false
        }
        model.upload(urls, into: target)
        return true
    }

    // MARK: Renaming

    /// What's selected when a name starts being typed: like Finder, the name
    /// and not its extension.
    static func nameRange(of entry: RemoteFileEntry) -> NSRange {
        let stem = entry.isDirectory ? entry.name : (entry.name as NSString).deletingPathExtension
        return NSRange(location: 0, length: (stem.isEmpty ? entry.name : stem).utf16.count)
    }

    // MARK: Right-click menu

    /// Fills the right-click menu for what's chosen; nothing chosen is the
    /// folder that's open.
    func fillMenu(_ menu: NSMenu, for chosen: [RemoteFileEntry], rename: @escaping () -> Void) {
        menu.removeAllItems()
        guard model.isBrowsing else { return }

        if chosen.count == 1, let only = chosen.first {
            menu.addItem(ActionMenuItem("Open") { [model] in model.open(only) })
            if !only.isDirectory, !only.isSpecial {
                let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
                openWith.submenu = openWithMenu(for: only)
                menu.addItem(openWith)
                menu.addItem(ActionMenuItem("Quick Look") { [model] in model.quickLook() })
            }
            menu.addItem(.separator())
        }
        if !chosen.isEmpty {
            menu.addItem(ActionMenuItem("Download") { [model] in model.downloadSelection() })
            menu.addItem(ActionMenuItem("Download To…") { [model] in model.chooseFolderAndDownload() })
            menu.addItem(ActionMenuItem("Copy To…") { [model] in model.chooseWhereToCopy() })
            menu.addItem(.separator())
            if chosen.count == 1 {
                menu.addItem(ActionMenuItem("Rename", handler: rename))
            }
            menu.addItem(ActionMenuItem("Delete…") { [model] in model.deleteSelection() })
            menu.addItem(ActionMenuItem(chosen.count == 1 ? "Copy Path" : "Copy Paths") { [model] in model.copyPaths() })
            menu.addItem(.separator())
        }
        menu.addItem(ActionMenuItem("New Folder…") { [model] in model.isNamingNewFolder = true })
        menu.addItem(ActionMenuItem("Upload…") { [model] in model.chooseFilesToUpload() })
        menu.addItem(ActionMenuItem("Reload") { [model] in model.reload() })
    }

    private func openWithMenu(for entry: RemoteFileEntry) -> NSMenu {
        let menu = NSMenu()
        let type = FileKinds.type(for: MediaFileTypes.fileExtension(entry.name)) ?? .data
        let usual = NSWorkspace.shared.urlForApplication(toOpen: type)
        // The sandbox only lets the app start others it can see, which
        // leaves out ones kept in the home folder. The usual app is
        // started by the Mac instead, wherever it is, and Other… reaches
        // the rest.
        var applications = NSWorkspace.shared.urlsForApplications(toOpen: type).filter { application in
            application != usual && FileManager.default.isReadableFile(atPath: application.appendingPathComponent("Contents/Info.plist").path)
        }
        if let usual { applications.insert(usual, at: 0) }

        for (index, application) in applications.prefix(15).enumerated() {
            let isUsual = index == 0 && usual != nil
            let name = FileKinds.appName(at: application)
            let item = ActionMenuItem(isUsual ? "\(name) (default)" : name) { [model] in
                model.openInApp(entry, with: isUsual ? nil : application)
            }
            let icon = NSWorkspace.shared.icon(forFile: application.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
            if isUsual, applications.count > 1 { menu.addItem(.separator()) }
        }
        if !applications.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ActionMenuItem("Other…") { [model] in
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.application]
            panel.allowsMultipleSelection = false
            panel.prompt = "Open"
            panel.message = "Choose an app to open “\(entry.name)” with."
            if panel.runModal() == .OK, let application = panel.url {
                model.openInApp(entry, with: application)
            }
        })
        return menu
    }
}

/// What a drag to Finder promises: one file or folder on a server.
nonisolated struct PromisedEntry: Sendable {
    let path: String
    let name: String
    let connector: PlaceConnector
}

/// A file promise that also says which file it is, for drops back onto the
/// same window.
final class EntryPromiseProvider: NSFilePromiseProvider {
    var entryPath = ""

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [FileListActions.entryType]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == FileListActions.entryType ? entryPath : super.pasteboardPropertyList(forType: type)
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run() {
        handler()
    }
}
