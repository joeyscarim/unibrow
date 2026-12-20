import AppKit
import SwiftUI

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
        table.registerForDraggedTypes(FileListActions.droppedTypes)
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
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
        let model: BrowserModel
        let actions: FileListActions
        weak var table: FileTableView?
        private var entries: [RemoteFileEntry] = []
        /// True while the table is being brought in line with the model, so
        /// the changes that causes aren't sent back as if the person made them.
        private var isSyncing = false

        init(model: BrowserModel) {
            self.model = model
            actions = FileListActions(model: model)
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
            field.currentEditor()?.selectedRange = FileListActions.nameRange(of: entries[row])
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
            entries.indices.contains(row) ? actions.pasteboardWriter(for: entries[row]) : nil
        }

        // MARK: Dropping in

        private func folder(at row: Int, _ dropOperation: NSTableView.DropOperation) -> RemoteFileEntry? {
            dropOperation == .on && entries.indices.contains(row) && entries[row].isDirectory ? entries[row] : nil
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            let folder = folder(at: row, dropOperation)
            let fromHere = (info.draggingSource as? NSTableView) === tableView
            let operation = actions.dropOperation(info, onto: folder, fromHere: fromHere, among: entries)
            // An upload that isn't onto a folder lights up the whole list.
            if operation == .copy, folder == nil {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return operation
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            let fromHere = (info.draggingSource as? NSTableView) === tableView
            return actions.acceptDrop(info, onto: folder(at: row, dropOperation), fromHere: fromHere, among: entries)
        }

        // MARK: Right-click menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard let table else { return menu.removeAllItems() }
            // Right-clicking something that isn't selected means that one thing.
            let clicked = table.clickedRow
            if clicked >= 0, !table.selectedRowIndexes.contains(clicked) {
                table.selectRowIndexes([clicked], byExtendingSelection: false)
            } else if clicked < 0 {
                table.deselectAll(nil)
            }
            pushSelection()
            actions.fillMenu(menu, for: selectedEntries) { [weak self] in self?.renameSelected() }
        }
    }
}

/// The table itself, with the keys Finder uses: Space for Quick Look, Return
/// to rename, Command-Down to open.
final class FileTableView: NSTableView {
    var onSpace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onOpen: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Switching from icons leaves the keyboard with nothing; it carries
        // on here.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window else { return }
            window.makeFirstResponder(self)
        }
    }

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
