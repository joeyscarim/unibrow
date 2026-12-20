import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The file list. It's an AppKit table rather than a SwiftUI one for the
/// things Finder has taught people to expect: dragging to and from Finder,
/// dropping onto a folder, renaming in place, and typing to select.
struct FileTable: NSViewRepresentable {
    @ObservedObject var model: BrowserModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let table = FileTableView()
        table.style = .fullWidth
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = true
        table.allowsTypeSelect = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        func addColumn(_ key: FileSort.Key, _ title: String, width: CGFloat, minWidth: CGFloat) {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            column.title = title
            column.width = width
            column.minWidth = minWidth
            column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: true)
            table.addTableColumn(column)
        }
        addColumn(.name, "Name", width: 340, minWidth: 160)
        addColumn(.modified, "Date Modified", width: 170, minWidth: 100)
        addColumn(.size, "Size", width: 90, minWidth: 60)
        addColumn(.kind, "Kind", width: 160, minWidth: 80)
        table.autosaveName = "UnibrowFileTable"
        table.autosaveTableColumns = true

        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.registerForDraggedTypes([.fileURL, Coordinator.entryType])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)

        let menu = NSMenu()
        menu.delegate = coordinator
        table.menu = menu

        table.onSpace = { [weak model] in model?.quickLook() }
        table.onReturn = { [weak coordinator] in coordinator?.renameSelected() }
        table.onOpen = { [weak coordinator] in coordinator?.openSelected() }
        coordinator.table = table

        let scrollView = NSScrollView()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.sync()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate,
        NSFilePromiseProviderDelegate {
        /// Rides along on a drag that starts here, so a drop back onto a
        /// folder in the same list is known to be a move on the server.
        static let entryType = NSPasteboard.PasteboardType("com.joeyscarim.unibrow.entry-path")

        let model: BrowserModel
        weak var table: FileTableView?
        private var entries: [RemoteFileEntry] = []
        /// True while the table is being brought in line with the model, so
        /// the changes that causes aren't sent back as if the person made them.
        private var isSyncing = false

        private let promiseQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.name = "unibrow.file-promises"
            return queue
        }()

        init(model: BrowserModel) {
            self.model = model
        }

        /// Brings the table in line with the model.
        func sync() {
            // Reloading would throw away a name that's being typed. It
            // catches up when the typing ends.
            guard let table, !isRenaming else { return }
            isSyncing = true
            defer { isSyncing = false }

            if entries != model.entries {
                entries = model.entries
                table.reloadData()
            }
            let selected = Set(model.selection.map(\.path))
            let rows = IndexSet(entries.indices.filter { selected.contains(entries[$0].path) })
            if table.selectedRowIndexes != rows {
                table.selectRowIndexes(rows, byExtendingSelection: false)
            }

            let descriptor = NSSortDescriptor(key: model.sort.key.rawValue, ascending: model.sort.ascending)
            if table.sortDescriptors.first != descriptor {
                table.sortDescriptors = [descriptor]
            }

            if let path = model.revealPath, let row = entries.firstIndex(where: { $0.path == path }) {
                table.scrollRowToVisible(row)
                DispatchQueue.main.async { [self] in
                    if model.revealPath == path { model.revealPath = nil }
                }
            }
            if let path = model.renamingPath {
                let row = entries.firstIndex { $0.path == path }
                DispatchQueue.main.async { [self] in
                    model.renamingPath = nil
                    if let row { beginRenaming(row: row) }
                }
            }
        }

        /// A name in the list is being typed.
        private var isRenaming: Bool {
            guard let table, let editor = table.window?.firstResponder as? NSTextView,
                  let field = editor.delegate as? NSTextField else { return false }
            return field.isDescendant(of: table)
        }

        private var selectedEntries: [RemoteFileEntry] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        }

        private func pushSelection() {
            let selected = selectedEntries
            if model.selection != selected { model.selection = selected }
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, entries.indices.contains(row) else { return nil }
            let entry = entries[row]
            let key = FileSort.Key(rawValue: tableColumn.identifier.rawValue) ?? .name

            if key == .name {
                let identifier = NSUserInterfaceItemIdentifier("NameCell")
                let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? FileCellView
                    ?? FileCellView(identifier: identifier, hasIcon: true)
                cell.imageView?.image = FileKinds.icon(for: entry)
                cell.textField?.stringValue = entry.name
                cell.textField?.delegate = self
                cell.textField?.isEditable = false
                // Hidden files are paler, as in Finder.
                cell.alphaValue = entry.isHidden || entry.name.hasPrefix(".") ? 0.55 : 1
                return cell
            }

            let identifier = NSUserInterfaceItemIdentifier("TextCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? FileCellView
                ?? FileCellView(identifier: identifier, hasIcon: false)
            cell.textField?.textColor = .secondaryLabelColor
            switch key {
            case .modified:
                cell.textField?.stringValue = entry.modificationDate.map(FileKinds.date) ?? "--"
                cell.textField?.alignment = .left
            case .size:
                cell.textField?.stringValue = entry.isDirectory ? "--" : entry.size.map(FileKinds.size) ?? "--"
                cell.textField?.alignment = .right
            default:
                cell.textField?.stringValue = FileKinds.kind(of: entry) + (entry.isSymbolicLink ? " (link)" : "")
                cell.textField?.alignment = .left
            }
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            // While syncing, the table is being told the model's selection.
            if !isSyncing { pushSelection() }
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isSyncing, let descriptor = tableView.sortDescriptors.first,
                  let key = descriptor.key.flatMap(FileSort.Key.init(rawValue:)) else { return }
            model.sort = FileSort(key: key, ascending: descriptor.ascending)
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            entries.indices.contains(row) ? entries[row].name : nil
        }

        // MARK: Opening and renaming

        @objc func doubleClicked(_ sender: Any?) {
            guard let table, entries.indices.contains(table.clickedRow) else { return }
            model.open(entries[table.clickedRow])
        }

        func openSelected() {
            guard let entry = selectedEntries.first, selectedEntries.count == 1 else { return }
            model.open(entry)
        }

        func renameSelected() {
            guard let table, table.selectedRowIndexes.count == 1, let row = table.selectedRowIndexes.first else { return }
            beginRenaming(row: row)
        }

        private func beginRenaming(row: Int) {
            guard let table, entries.indices.contains(row), table.numberOfColumns > 0 else { return }
            let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier(FileSort.Key.name.rawValue))
            guard column >= 0,
                  let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return }
            table.scrollRowToVisible(row)
            field.isEditable = true
            table.window?.makeFirstResponder(field)
            // Like Finder: the name is selected, the extension isn't.
            let entry = entries[row]
            let stem = entry.isDirectory ? entry.name : (entry.name as NSString).deletingPathExtension
            let length = (stem.isEmpty ? entry.name : stem).utf16.count
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let table, let field = notification.object as? NSTextField else { return }
            field.isEditable = false
            let row = table.row(for: field)
            guard entries.indices.contains(row) else { return }
            let entry = entries[row]
            let typed = field.stringValue
            // Shown as it was until the server has agreed to the new name.
            field.stringValue = entry.name
            let movement = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
            if movement != .cancel {
                model.rename(entry, to: typed)
            }
            DispatchQueue.main.async { [self] in
                table.window?.makeFirstResponder(table)
                // Anything that changed while the name was being typed.
                sync()
            }
        }

        // MARK: Dragging out

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard entries.indices.contains(row), let session = model.session else { return nil }
            let entry = entries[row]
            guard !entry.isSpecial else { return nil }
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

        private func draggedEntries(_ info: NSDraggingInfo) -> [RemoteFileEntry] {
            let paths = Set(info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: Self.entryType) } ?? [])
            return entries.filter { paths.contains($0.path) }
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard model.isBrowsing else { return [] }
            let folder: RemoteFileEntry? = dropOperation == .on && entries.indices.contains(row) && entries[row].isDirectory
                ? entries[row] : nil

            // From this same list: a move, and only onto a folder.
            if (info.draggingSource as? NSTableView) === tableView {
                guard let folder else { return [] }
                let moving = draggedEntries(info)
                let wouldLoop = moving.contains { $0.path == folder.path || ($0.isDirectory && RemotePath.isInside(folder.path, folder: $0.path)) }
                return moving.isEmpty || wouldLoop ? [] : .move
            }

            // From Finder: an upload, into the folder under the pointer or
            // else into the one that's open.
            guard info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else {
                return []
            }
            if folder == nil {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return .copy
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            let folder: RemoteFileEntry? = dropOperation == .on && entries.indices.contains(row) && entries[row].isDirectory
                ? entries[row] : nil

            if (info.draggingSource as? NSTableView) === tableView {
                let moving = draggedEntries(info)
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

        // MARK: Right-click menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, model.isBrowsing else { return }

            // Right-clicking something that isn't selected means that one thing.
            let clicked = table.clickedRow
            if clicked >= 0, !table.selectedRowIndexes.contains(clicked) {
                table.selectRowIndexes([clicked], byExtendingSelection: false)
            } else if clicked < 0 {
                table.deselectAll(nil)
            }
            pushSelection()
            let chosen = selectedEntries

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
                    menu.addItem(ActionMenuItem("Rename") { [weak self] in self?.renameSelected() })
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
}

/// What a drag to Finder promises: one file or folder on a server.
nonisolated struct PromisedEntry: Sendable {
    let path: String
    let name: String
    let connector: PlaceConnector
}

/// A file promise that also says which row it is, for drops back onto the list.
final class EntryPromiseProvider: NSFilePromiseProvider {
    var entryPath = ""

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [FileTable.Coordinator.entryType]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == FileTable.Coordinator.entryType ? entryPath : super.pasteboardPropertyList(forType: type)
    }
}

/// The table itself, with the keys Finder uses: Space for Quick Look, Return
/// to rename, Command-Down to open.
final class FileTableView: NSTableView {
    var onSpace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onOpen: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, modifiers) {
        case (49, []):
            onSpace?()
        case (36, []), (76, []):
            onReturn?()
        case (125, [.command]):
            onOpen?()
        default:
            super.keyDown(with: event)
        }
    }
}

/// One cell: text, with an icon in front for the name column.
final class FileCellView: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, hasIcon: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier

        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        field.isBordered = false
        field.drawsBackground = false
        field.cell?.usesSingleLineMode = true
        field.focusRingType = .none
        addSubview(field)
        textField = field

        if hasIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            ])
        } else {
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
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
