import AppKit
import SwiftUI

/// The open folder as a grid of icons, like Finder's icon view. It does what
/// the list does: dragging to and from Finder, dropping onto a folder,
/// renaming in place, typing to select, and the same right-click menu. There
/// are no column headers to sort by, so View → Sort By does that.
struct FileIconView: NSViewRepresentable {
    @ObservedObject var model: BrowserModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = FileIconItem.size
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 10
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        let grid = FileIconCollectionView()
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.controlBackgroundColor]
        grid.register(FileIconItem.self, forItemWithIdentifier: FileIconItem.identifier)
        // A drop between two icons means the open folder, so no gap is shown.
        grid.register(
            NoGapIndicator.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindInterItemGapIndicator,
            withIdentifier: NoGapIndicator.identifier
        )
        grid.dataSource = coordinator
        grid.delegate = coordinator
        grid.registerForDraggedTypes(FileListActions.droppedTypes)
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask([.move, .copy], forLocal: true)

        let menu = NSMenu()
        menu.delegate = coordinator
        grid.menu = menu

        grid.onSpace = { [weak model] in model?.quickLook() }
        grid.onReturn = { [weak coordinator] in coordinator?.renameSelected() }
        grid.onOpen = { [weak coordinator] in coordinator?.openSelected() }
        grid.onDoubleClick = { [weak coordinator] index in coordinator?.open(at: index) }
        grid.onRightClick = { [weak coordinator] index in coordinator?.rightClicked(at: index) }
        grid.onTypeSelect = { [weak coordinator] typed in coordinator?.select(startingWith: typed) }
        grid.onFocusChange = { [weak coordinator] in coordinator?.refreshLooks() }
        coordinator.grid = grid

        let scrollView = NSScrollView()
        scrollView.documentView = grid
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.sync()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
        let model: BrowserModel
        let actions: FileListActions
        weak var grid: FileIconCollectionView?
        private var entries: [RemoteFileEntry] = []
        /// The icon whose name is being typed.
        private var renamingIndex: Int?
        /// Escape was pressed while typing a name, so it's left as it was.
        private var isCancellingRename = false

        init(model: BrowserModel) {
            self.model = model
            actions = FileListActions(model: model)
        }

        /// Brings the grid in line with the model.
        func sync() {
            // Reloading would throw away a name that's being typed. It
            // catches up when the typing ends.
            guard let grid, renamingIndex == nil else { return }

            if entries != model.entries {
                entries = model.entries
                grid.reloadData()
            }
            let selected = Set(model.selection.map(\.path))
            let paths = Set(entries.indices.filter { selected.contains(entries[$0].path) }.map { IndexPath(item: $0, section: 0) })
            if grid.selectionIndexPaths != paths {
                grid.selectionIndexPaths = paths
                refreshLooks()
            }

            if let path = model.revealPath, let index = entries.firstIndex(where: { $0.path == path }) {
                grid.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestHorizontalEdge)
                DispatchQueue.main.async { [self] in
                    if model.revealPath == path { model.revealPath = nil }
                }
            }
            if let path = model.renamingPath {
                let index = entries.firstIndex { $0.path == path }
                DispatchQueue.main.async { [self] in
                    model.renamingPath = nil
                    if let index { beginRenaming(at: index) }
                }
            }
        }

        private var selectedEntries: [RemoteFileEntry] {
            guard let grid else { return [] }
            return grid.selectionIndexPaths.map(\.item).sorted().compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        }

        private func pushSelection() {
            let selected = selectedEntries
            if model.selection != selected { model.selection = selected }
        }

        /// Selects one icon and nothing else, as a click would.
        private func selectOnly(_ index: Int) {
            guard let grid else { return }
            let path = IndexPath(item: index, section: 0)
            grid.selectionIndexPaths = [path]
            grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            refreshLooks()
            pushSelection()
        }

        /// Redraws the icons on screen for whether the grid has the keyboard.
        func refreshLooks() {
            guard let grid else { return }
            let isFocused = grid.isFocused
            for case let item as FileIconItem in grid.visibleItems() {
                item.isFocused = isFocused
            }
        }

        // MARK: Items

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            entries.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath)
            guard let icon = item as? FileIconItem, entries.indices.contains(indexPath.item) else { return item }
            let entry = entries[indexPath.item]
            icon.show(entry)
            icon.textField?.delegate = self
            icon.isFocused = grid?.isFocused ?? false
            icon.view.toolTip = entry.name
            return icon
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            pushSelection()
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            pushSelection()
        }

        // MARK: Opening, renaming and typing to select

        func open(at index: Int) {
            guard entries.indices.contains(index) else { return }
            model.open(entries[index])
        }

        func openSelected() {
            guard let entry = selectedEntries.first, selectedEntries.count == 1 else { return }
            model.open(entry)
        }

        func renameSelected() {
            guard let grid, grid.selectionIndexPaths.count == 1, let index = grid.selectionIndexPaths.first?.item else { return }
            beginRenaming(at: index)
        }

        /// Like Finder: the first name that starts with what's been typed.
        func select(startingWith typed: String) {
            let match = entries.firstIndex {
                $0.name.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
            }
            if let match { selectOnly(match) }
        }

        private func beginRenaming(at index: Int) {
            guard let grid, entries.indices.contains(index) else { return }
            let path = IndexPath(item: index, section: 0)
            grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            grid.layoutSubtreeIfNeeded()
            guard let item = grid.item(at: path) as? FileIconItem, let field = item.textField else { return }
            renamingIndex = index
            item.startEditing()
            grid.window?.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = FileListActions.nameRange(of: entries[index])
        }

        /// A text field takes Escape for finishing a word, not for stopping;
        /// here it stops, as it does in the list.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)), renamingIndex != nil else { return false }
            isCancellingRename = true
            grid?.window?.makeFirstResponder(grid)
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let grid, let field = notification.object as? NSTextField, let index = renamingIndex else { return }
            renamingIndex = nil
            let cancelled = isCancellingRename
            isCancellingRename = false
            let item = grid.item(at: IndexPath(item: index, section: 0)) as? FileIconItem
            item?.stopEditing()
            guard entries.indices.contains(index) else { return }
            let entry = entries[index]
            let typed = field.stringValue
            // Shown as it was until the server has agreed to the new name.
            field.stringValue = entry.name
            let movement = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
            if movement != .cancel, !cancelled {
                model.rename(entry, to: typed)
            }
            DispatchQueue.main.async { [self] in
                grid.window?.makeFirstResponder(grid)
                // Anything that changed while the name was being typed.
                sync()
            }
        }

        // MARK: Dragging out

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
            renamingIndex == nil
        }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            entries.indices.contains(indexPath.item) ? actions.pasteboardWriter(for: entries[indexPath.item]) : nil
        }

        // MARK: Dropping in

        private func folder(at indexPath: IndexPath, _ dropOperation: NSCollectionView.DropOperation) -> RemoteFileEntry? {
            let index = indexPath.item
            return dropOperation == .on && entries.indices.contains(index) && entries[index].isDirectory ? entries[index] : nil
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            validateDrop draggingInfo: NSDraggingInfo,
            proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
            dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
        ) -> NSDragOperation {
            let folder = folder(at: proposedDropIndexPath.pointee as IndexPath, proposedDropOperation.pointee)
            let fromHere = (draggingInfo.draggingSource as? NSCollectionView) === collectionView
            let operation = actions.dropOperation(draggingInfo, onto: folder, fromHere: fromHere, among: entries)
            // An upload that isn't onto a folder lights up the whole grid.
            grid?.isDropTarget = operation == .copy && folder == nil
            return operation
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            acceptDrop draggingInfo: NSDraggingInfo,
            indexPath: IndexPath,
            dropOperation: NSCollectionView.DropOperation
        ) -> Bool {
            grid?.isDropTarget = false
            let fromHere = (draggingInfo.draggingSource as? NSCollectionView) === collectionView
            return actions.acceptDrop(draggingInfo, onto: folder(at: indexPath, dropOperation), fromHere: fromHere, among: entries)
        }

        // MARK: Right-click menu

        /// Right-clicking something that isn't selected means that one
        /// thing, and right-clicking between the icons means the folder.
        func rightClicked(at index: Int?) {
            guard let grid else { return }
            if let index {
                if !grid.selectionIndexPaths.contains(IndexPath(item: index, section: 0)) { selectOnly(index) }
            } else {
                grid.selectionIndexPaths = []
                refreshLooks()
            }
            pushSelection()
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            actions.fillMenu(menu, for: selectedEntries) { [weak self] in self?.renameSelected() }
        }
    }
}

/// The grid itself, with the keys Finder uses: Space for Quick Look, Return
/// to rename, Command-Down to open, and typing a name to select it.
final class FileIconCollectionView: NSCollectionView {
    var onSpace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onOpen: (() -> Void)?
    var onDoubleClick: ((Int) -> Void)?
    var onRightClick: ((Int?) -> Void)?
    var onTypeSelect: ((String) -> Void)?
    var onFocusChange: (() -> Void)?

    /// Outlines the grid while files from Finder are over it.
    var isDropTarget = false {
        didSet { if isDropTarget != oldValue { needsDisplay = true } }
    }

    private var typed = ""
    private var lastTyped = Date.distantPast

    var isFocused: Bool {
        guard let window, window.isKeyWindow else { return false }
        return window.firstResponder === self
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Switching from the list leaves the keyboard with nothing; it
        // carries on here.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window else { return }
            window.makeFirstResponder(self)
        }
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: name, object: window)
        }
    }

    @objc private func windowKeyChanged() {
        onFocusChange?()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.onFocusChange?() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.onFocusChange?() }
        return resigned
    }

    private func index(at event: NSEvent) -> Int? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let index = index(at: event) {
            onDoubleClick?(index)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onRightClick?(index(at: event))
        return super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, modifiers) {
        case (49, []) where typed.isEmpty || Date().timeIntervalSince(lastTyped) > 1:
            onSpace?()
        case (36, []), (76, []):
            onReturn?()
        case (125, [.command]):
            onOpen?()
        default:
            if modifiers.subtracting(.shift).isEmpty, let characters = event.characters, isTypeable(characters) {
                if Date().timeIntervalSince(lastTyped) > 1 { typed = "" }
                typed += characters
                lastTyped = Date()
                onTypeSelect?(typed)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// Letters, numbers and punctuation, not arrows or other keys.
    private func isTypeable(_ characters: String) -> Bool {
        !characters.isEmpty && characters.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDropTarget = false
        super.draggingEnded(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isDropTarget, let clip = enclosingScrollView?.contentView else { return }
        let shown = convert(clip.bounds, from: clip).insetBy(dx: 2, dy: 2)
        let outline = NSBezierPath(roundedRect: shown, xRadius: 6, yRadius: 6)
        outline.lineWidth = 3
        NSColor.controlAccentColor.setStroke()
        outline.stroke()
    }
}

/// One icon: the file's picture with its name under it, both highlighted
/// when it's selected, as in Finder.
final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileIconItem")
    static let size = NSSize(width: 104, height: 104)
    private static let iconSize: CGFloat = 64
    private static let nameWidth: CGFloat = 96

    private let picture = NSImageView()
    private let pictureBackground = NSBox()
    private let name = NSTextField(wrappingLabelWithString: "")
    private let nameBackground = NSBox()
    private var isEditing = false

    /// Whether the grid has the keyboard, which makes a selected name the
    /// accent color instead of gray.
    var isFocused = false {
        didSet { if isFocused != oldValue { updateLook() } }
    }

    override var isSelected: Bool {
        didSet { updateLook() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateLook() }
    }

    override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))

        for box in [pictureBackground, nameBackground] {
            box.boxType = .custom
            box.borderWidth = 0
            box.cornerRadius = 4
            box.fillColor = .clear
            box.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(box)
        }
        pictureBackground.cornerRadius = 6

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(picture)

        name.alignment = .center
        name.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byWordWrapping
        name.cell?.truncatesLastVisibleLine = true
        name.preferredMaxLayoutWidth = Self.nameWidth
        name.isEditable = false
        name.isSelectable = false
        name.focusRingType = .none
        name.drawsBackground = false
        name.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(name)
        textField = name
        imageView = picture

        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            picture.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            picture.widthAnchor.constraint(equalToConstant: Self.iconSize),
            picture.heightAnchor.constraint(equalToConstant: Self.iconSize),

            pictureBackground.centerXAnchor.constraint(equalTo: picture.centerXAnchor),
            pictureBackground.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
            pictureBackground.widthAnchor.constraint(equalTo: picture.widthAnchor, constant: 8),
            pictureBackground.heightAnchor.constraint(equalTo: picture.heightAnchor, constant: 8),

            name.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            name.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            name.widthAnchor.constraint(lessThanOrEqualToConstant: Self.nameWidth),

            nameBackground.leadingAnchor.constraint(equalTo: name.leadingAnchor, constant: -3),
            nameBackground.trailingAnchor.constraint(equalTo: name.trailingAnchor, constant: 3),
            nameBackground.topAnchor.constraint(equalTo: name.topAnchor, constant: -1),
            nameBackground.bottomAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
        ])
        view = root
    }

    func show(_ entry: RemoteFileEntry) {
        picture.image = FileKinds.icon(for: entry)
        name.stringValue = entry.name
        // Hidden files are paler, as in Finder.
        view.alphaValue = entry.isHidden || entry.name.hasPrefix(".") ? 0.55 : 1
        stopEditing()
    }

    func startEditing() {
        isEditing = true
        name.isEditable = true
        name.isSelectable = true
        name.drawsBackground = true
        name.backgroundColor = .textBackgroundColor
        updateLook()
    }

    func stopEditing() {
        isEditing = false
        name.isEditable = false
        name.isSelectable = false
        name.drawsBackground = false
        updateLook()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopEditing()
    }

    private func updateLook() {
        let on = isSelected || highlightState == .forSelection
        pictureBackground.fillColor = on ? .unemphasizedSelectedContentBackgroundColor : .clear
        if on, !isEditing {
            nameBackground.fillColor = isFocused ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
            name.textColor = isFocused ? .alternateSelectedControlTextColor : .labelColor
        } else {
            nameBackground.fillColor = .clear
            name.textColor = .labelColor
        }
    }
}

/// Shown between two icons while something is dragged over them: nothing.
final class NoGapIndicator: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("NoGapIndicator")
}
