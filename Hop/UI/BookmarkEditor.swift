import AppKit
import Observation

// MARK: - Window

/// The bookmark editor: a regular window with every space, folder and bookmark in an outline.
/// Edits made here are Hop's own layer (see `BookmarkEdits`); Safari's bookmarks are never changed.
@MainActor
final class BookmarkEditorWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private(set) var window: NSWindow?
    private(set) var editor: BookmarkEditorViewController?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show(select id: String? = nil, editAddress: Bool = false, rename: Bool = false) {
        let w = makeWindowIfNeeded()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        if let id { editor?.reveal(id, edit: editAddress ? .address : rename ? .name : nil) }
    }

    @discardableResult
    func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }
        let vc = BookmarkEditorViewController(model: model)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Bookmarks"
        w.contentViewController = vc
        w.setContentSize(NSSize(width: 760, height: 560))
        w.contentMinSize = NSSize(width: 560, height: 360)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.toolbar = vc.makeToolbar()
        w.toolbarStyle = .unified
        w.center()
        w.setFrameAutosaveName("HopBookmarkEditor")
        window = w
        editor = vc
        return w
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.bookmarks.undoManager }
}

// MARK: - Outline items

/// One row of the editor's outline. Reused by id across reloads so the outline keeps its identity.
final class EditorNode: NSObject {
    enum Kind { case space, folder, link, deletedHeader, deleted }
    let key: String
    var kind: Kind = .link
    var bookmark: Bookmark?
    var children: [EditorNode] = []
    weak var parent: EditorNode?

    init(key: String) { self.key = key }

    var id: String { bookmark?.id ?? key }
    var isContainer: Bool { kind == .space || kind == .folder || kind == .deletedHeader }
    var isEditable: Bool { kind == .space || kind == .folder || kind == .link }
}

final class EditorOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onReturn?()          // Return, Enter → rename
        case 51, 117: onDelete?()         // Delete, Forward Delete
        default: super.keyDown(with: event)
        }
    }
}

final class EditorCellView: NSTableCellView {
    var representedKey: String?
    /// Marks bookmarks shown on top in the sidebar (name column only).
    var badge: NSImageView?
}

// MARK: - Editor

@MainActor
final class BookmarkEditorViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate,
    NSTextFieldDelegate, NSSearchFieldDelegate, NSMenuDelegate, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {

    enum Column: String {
        case name, address, status
        var id: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("col." + rawValue) }
    }

    private struct Editing {
        let field: NSTextField
        let key: String
        let column: Column
        let original: String
    }

    static let nodeType = NSPasteboard.PasteboardType("dev.hop.bookmark-node")
    private static let urlNameType = NSPasteboard.PasteboardType("public.url-name")
    private static let webURLsWithTitlesType = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
    private static let deletedHeaderKey = "hop.editor.deleted"
    private static let placeholderURL = "https://"
    private static let expandedKey = "editorExpanded"

    private let model: AppModel
    private var store: BookmarkStore { model.bookmarks }
    private let outline = EditorOutlineView()
    private let scroll = NSScrollView()
    private let deletedToggle = NSButton(checkboxWithTitle: "Show Deleted", target: nil, action: nil)
    private weak var searchField: NSSearchField?

    private var roots: [EditorNode] = []
    private var cache: [String: EditorNode] = [:]
    private var expanded: Set<String>
    private var query = ""
    private(set) var showDeleted = false
    private var editing: Editing?
    private var editCancelled = false
    private var pendingReload = false
    private var isReloading = false

    init(model: AppModel) {
        self.model = model
        if let saved = UserDefaults.standard.stringArray(forKey: Self.expandedKey) {
            expanded = Set(saved)
        } else {
            expanded = Set(model.bookmarks.library.roots.map(\.id))
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: View

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 560))

        configureOutline()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(separator)

        let info = NSImageView(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil) ?? NSImage())
        info.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        info.contentTintColor = .secondaryLabelColor
        let note = NSTextField(labelWithString: "Edits you make in Hop stay on this Mac. Safari’s bookmarks and iCloud aren’t changed.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        deletedToggle.target = self
        deletedToggle.action = #selector(toggleShowDeleted(_:))
        deletedToggle.controlSize = .small
        deletedToggle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let footer = NSStackView(views: [info, note, NSView(), deletedToggle])
        footer.orientation = .horizontal
        footer.spacing = 6
        footer.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 30),
        ])
        view = root
        reload()
        observeLibrary()
    }

    private func configureOutline() {
        let name = NSTableColumn(identifier: Column.name.id)
        name.title = "Name"
        name.width = 300
        name.minWidth = 160
        let address = NSTableColumn(identifier: Column.address.id)
        address.title = "Address"
        address.width = 280
        address.minWidth = 120
        let status = NSTableColumn(identifier: Column.status.id)
        status.title = "Location"
        status.width = 130
        status.minWidth = 90
        status.resizingMask = .userResizingMask
        status.headerToolTip = Self.locationHelp
        for c in [name, address, status] { outline.addTableColumn(c) }
        outline.outlineTableColumn = name

        outline.style = .inset
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.rowHeight = 24
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.floatsGroupRows = false
        outline.autosaveName = "HopBookmarkEditorColumns"
        outline.autosaveTableColumns = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.onReturn = { [weak self] in self?.renameSelection() }
        outline.onDelete = { [weak self] in self?.deleteSelection(nil) }

        outline.registerForDraggedTypes([Self.nodeType, .URL, Self.webURLsWithTitlesType, .string])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.draggingDestinationFeedbackStyle = .regular

        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
    }

    // MARK: Toolbar

    private enum ToolbarID {
        static let add = NSToolbarItem.Identifier("hop.editor.add")
        static let delete = NSToolbarItem.Identifier("hop.editor.delete")
        static let more = NSToolbarItem.Identifier("hop.editor.more")
        static let search = NSToolbarItem.Identifier("hop.editor.search")
    }

    func makeToolbar() -> NSToolbar {
        let t = NSToolbar(identifier: "HopBookmarkEditorToolbar")
        t.delegate = self
        t.displayMode = .iconOnly
        t.allowsUserCustomization = false
        return t
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, ToolbarID.add, ToolbarID.delete, ToolbarID.more, ToolbarID.search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case ToolbarID.add:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New")
            item.label = "New"
            item.toolTip = "New Bookmark, Folder or Space"
            let menu = NSMenu()
            add(menu, "New Bookmark", #selector(newBookmarkFromToolbar(_:)))
            add(menu, "New Folder", #selector(newFolderFromToolbar(_:)))
            menu.addItem(.separator())
            add(menu, "New Space", #selector(newSpace(_:)))
            item.menu = menu
            return item
        case ToolbarID.delete:
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete")
            item.label = "Delete"
            item.toolTip = "Delete"
            item.target = self
            item.action = #selector(deleteSelection(_:))
            item.isBordered = true
            return item
        case ToolbarID.more:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "More")
            item.label = "More"
            item.toolTip = "More"
            item.showsIndicator = false
            let menu = NSMenu()
            menu.delegate = self
            menu.identifier = NSUserInterfaceItemIdentifier("hop.editor.moreMenu")
            item.menu = menu
            return item
        case ToolbarID.search:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "Search Bookmarks"
            item.searchField.delegate = self
            item.searchField.sendsSearchStringImmediately = true
            searchField = item.searchField
            return item
        default:
            return nil
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == ToolbarID.delete { return !deletableKeys(of: selectedNodes()).isEmpty }
        return true
    }

    // MARK: Building the tree

    private func node(_ key: String) -> EditorNode {
        if let n = cache[key] { return n }
        let n = EditorNode(key: key)
        cache[key] = n
        return n
    }

    private func rebuildNodes() {
        let lib = store.library
        var used = Set<String>()
        func make(_ b: Bookmark, root: Bool, parent: EditorNode?) -> EditorNode {
            let n = node(b.id)
            used.insert(b.id)
            n.kind = root ? .space : (b.isFolder ? .folder : .link)
            n.bookmark = b
            n.parent = parent
            // Pull requests can't be edited, so only their folder is listed.
            n.children = b.id == lib.liveFolderID ? [] : b.children.map { make($0, root: false, parent: n) }
            return n
        }
        var out = lib.roots.map { make($0, root: true, parent: nil) }
        if !query.isEmpty { out = out.filter(prune) }

        if showDeleted, !lib.deleted.isEmpty {
            let header = node(Self.deletedHeaderKey)
            used.insert(header.key)
            header.kind = .deletedHeader
            header.bookmark = nil
            header.parent = nil
            header.children = lib.deleted.compactMap { b in
                guard query.isEmpty || matches(b) else { return nil }
                let n = node("deleted:" + b.id)
                used.insert(n.key)
                n.kind = .deleted
                n.bookmark = b
                n.parent = header
                n.children = []
                return n
            }
            if !header.children.isEmpty || query.isEmpty { out.append(header) }
        }
        roots = out
        cache = cache.filter { used.contains($0.key) }
    }

    private func matches(_ b: Bookmark) -> Bool {
        b.title.localizedStandardContains(query) || (b.urlString?.localizedStandardContains(query) ?? false)
    }

    /// Keeps matching items and the folders leading to them; a matching folder keeps its whole content.
    private func prune(_ n: EditorNode) -> Bool {
        guard let b = n.bookmark else { return false }
        if matches(b) { return true }
        n.children = n.children.filter(prune)
        return !n.children.isEmpty
    }

    // MARK: Reloading

    private func observeLibrary() {
        withObservationTracking {
            _ = store.library
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reload()
                    self.observeLibrary()
                }
            }
        }
    }

    func reload() {
        if editing != nil { pendingReload = true; return }
        pendingReload = false
        let selected = selectedKeys()
        let firstRow = outline.selectedRowIndexes.first
        isReloading = true
        rebuildNodes()
        outline.reloadData()
        outline.collapseItem(nil, collapseChildren: true)
        if query.isEmpty {
            applyExpansion(roots)
        } else {
            outline.expandItem(nil, expandChildren: true)
        }
        if let header = cache[Self.deletedHeaderKey], roots.contains(header) { outline.expandItem(header) }
        isReloading = false
        updateDeletedToggle()
        let rows = IndexSet(selected.compactMap { cache[$0] }.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        if !rows.isEmpty {
            outline.selectRowIndexes(rows, byExtendingSelection: false)
        } else if let firstRow, !selected.isEmpty, outline.numberOfRows > 0 {
            // The selected items went away (e.g. deleted): select what took their place.
            outline.selectRowIndexes([min(firstRow, outline.numberOfRows - 1)], byExtendingSelection: false)
        }
        view.window?.toolbar?.validateVisibleItems()
    }

    private func applyExpansion(_ nodes: [EditorNode]) {
        for n in nodes where n.isContainer && n.kind != .deletedHeader {
            if expanded.contains(n.id) {
                outline.expandItem(n)
                applyExpansion(n.children)
            }
        }
    }

    private func updateDeletedToggle() {
        let count = store.library.deleted.count
        deletedToggle.title = count > 0 ? "Show Deleted (\(count))" : "Show Deleted"
        deletedToggle.state = showDeleted ? .on : .off
        deletedToggle.isHidden = count == 0 && !showDeleted
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isReloading, query.isEmpty, let n = notification.userInfo?["NSObject"] as? EditorNode, n.bookmark != nil, n.kind != .deleted else { return }
        expanded.insert(n.id)
        saveExpanded()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isReloading, query.isEmpty, let n = notification.userInfo?["NSObject"] as? EditorNode, n.bookmark != nil, n.kind != .deleted else { return }
        expanded.remove(n.id)
        saveExpanded()
    }

    private func saveExpanded() {
        UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey)
    }

    // MARK: Selection & reveal

    private func selectedNodes() -> [EditorNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? EditorNode }
    }

    private func selectedKeys() -> [String] { selectedNodes().map(\.key) }

    /// Nodes an action applies to: the clicked row (or the selection, if the clicked row is part of it).
    private func targetNodes() -> [EditorNode] {
        let clicked = outline.clickedRow
        if clicked >= 0, !outline.selectedRowIndexes.contains(clicked) {
            return (outline.item(atRow: clicked) as? EditorNode).map { [$0] } ?? []
        }
        return selectedNodes()
    }

    private func select(keys: [String]) {
        let rows = IndexSet(keys.compactMap { cache[$0] }.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        guard !rows.isEmpty else { return }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        outline.scrollRowToVisible(rows.first!)
    }

    /// Expands the item's folders, selects it and scrolls to it; optionally starts editing a cell.
    func reveal(_ id: String, edit: Column? = nil) {
        endInlineEdit()
        if !query.isEmpty, (cache[id].map { outline.row(forItem: $0) } ?? -1) < 0 {
            searchField?.stringValue = ""
            query = ""
        }
        reload()
        for a in store.library.ancestors(of: id).reversed() {
            expanded.insert(a)
            if let n = cache[a] { outline.expandItem(n) }
        }
        saveExpanded()
        guard let n = cache[id] else { return }
        let row = outline.row(forItem: n)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        view.window?.makeFirstResponder(outline)
        if let edit { beginEditing(row: row, column: edit) }
    }

    func setShowDeleted(_ on: Bool) {
        showDeleted = on
        reload()
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? EditorNode)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? EditorNode)?.children ?? roots)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? EditorNode)?.isContainer ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? EditorNode)?.kind == .deletedHeader
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? EditorNode)?.kind != .deletedHeader
    }

    // MARK: Cells

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? EditorNode else { return nil }
        if n.kind == .deletedHeader {
            let cell = makeCell(NSUserInterfaceItemIdentifier("cell.header"), image: false)
            cell.textField?.stringValue = "Deleted in Hop"
            cell.textField?.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            cell.textField?.textColor = .secondaryLabelColor
            return cell
        }
        guard let b = n.bookmark, let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue.replacingOccurrences(of: "col.", with: "")) }) else { return nil }
        let lib = store.library
        switch column {
        case .name:
            let cell = makeCell(NSUserInterfaceItemIdentifier("cell.name"), image: true)
            cell.representedKey = n.key
            let field = cell.textField!
            field.stringValue = n.kind == .space ? displaySpaceTitle(b) : b.title
            field.font = n.kind == .space ? .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold) : .systemFont(ofSize: NSFont.systemFontSize)
            field.textColor = n.kind == .deleted ? .secondaryLabelColor : .labelColor
            field.toolTip = n.kind == .link ? b.title : nil
            cell.badge?.isHidden = !(n.kind == .link && lib.topIDs.contains(b.id))
            setIcon(for: n, in: cell)
            return cell
        case .address:
            let cell = makeCell(NSUserInterfaceItemIdentifier("cell.address"), image: false)
            cell.representedKey = n.key
            let field = cell.textField!
            field.stringValue = b.urlString ?? ""
            field.textColor = .secondaryLabelColor
            field.lineBreakMode = .byTruncatingMiddle
            field.toolTip = b.urlString
            return cell
        case .status:
            let cell = makeCell(NSUserInterfaceItemIdentifier("cell.status"), image: false)
            cell.representedKey = n.key
            let field = cell.textField!
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.textColor = .secondaryLabelColor
            if n.kind == .deleted {
                field.stringValue = "Deleted in Hop"
            } else if b.id == lib.liveFolderID {
                field.stringValue = "GitHub"
            } else if lib.hopItems.contains(b.id) {
                field.stringValue = "This Mac"
            } else if lib.editedItems.contains(b.id) {
                field.stringValue = "Edited on this Mac"
            } else {
                field.stringValue = "iCloud"
            }
            cell.toolTip = Self.locationHelp
            return cell
        }
    }

    private static let locationHelp = "Hop never changes Safari’s own bookmarks. Items marked “This Mac” or “Edited on this Mac” exist only in Hop on this Mac; “iCloud” items are Safari’s bookmarks as iCloud syncs them."

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, image: Bool) -> EditorCellView {
        if let v = outline.makeView(withIdentifier: id, owner: self) as? EditorCellView { return v }
        let v = EditorCellView()
        v.identifier = id
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.isEditable = false
        field.isSelectable = false
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.addSubview(field)
        v.textField = field
        if image {
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(iv)
            v.imageView = iv
            let badge = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "On Top") ?? NSImage())
            badge.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            badge.contentTintColor = .secondaryLabelColor
            badge.toolTip = "On Top in the sidebar"
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.setContentHuggingPriority(.required, for: .horizontal)
            badge.setContentCompressionResistancePriority(.required, for: .horizontal)
            badge.isHidden = true
            v.addSubview(badge)
            v.badge = badge
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16),
                iv.heightAnchor.constraint(equalToConstant: 16),
                field.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                // The pin sits at the right edge of the name column; the name keeps the rest (also while editing).
                field.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -4),
                badge.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                badge.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
            ])
        } else {
            field.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2).isActive = true
            field.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2).isActive = true
        }
        field.centerYAnchor.constraint(equalTo: v.centerYAnchor).isActive = true
        return v
    }

    private func displaySpaceTitle(_ b: Bookmark) -> String {
        BookmarkTree.splitEmoji(b.title).1
    }

    private func setIcon(for n: EditorNode, in cell: EditorCellView) {
        guard let iv = cell.imageView, let b = n.bookmark else { return }
        iv.contentTintColor = nil
        switch n.kind {
        case .space:
            if let emoji = BookmarkTree.splitEmoji(b.title).0 {
                iv.image = Self.emojiImage(emoji)
            } else {
                iv.image = symbol(spaceSymbol(b.id))
                iv.contentTintColor = .controlAccentColor
            }
        case .folder:
            iv.image = symbol(b.id == store.library.liveFolderID ? PullRequest.symbol : "folder")
            iv.contentTintColor = .controlAccentColor
        case .link, .deleted:
            if b.isFolder {
                iv.image = symbol("folder")
                iv.contentTintColor = .secondaryLabelColor
            } else {
                iv.image = favicon(for: b, key: n.key, cell: cell) ?? symbol("globe")
                if iv.image?.isTemplate == true { iv.contentTintColor = .secondaryLabelColor }
            }
        case .deletedHeader:
            iv.image = symbol("trash")
        }
        if n.kind == .deleted { iv.alphaValue = 0.6 } else { iv.alphaValue = 1 }
    }

    private func spaceSymbol(_ id: String) -> String {
        if let space = store.library.spaces.first(where: { $0.id == id }) { return space.symbol }
        return id == store.library.favoritesID ? "star" : "folder"
    }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    private func favicon(for b: Bookmark, key: String, cell: EditorCellView) -> NSImage? {
        guard let slot = Favicons.shared.slot(for: b.urlString) else { return nil }
        if let image = slot.image {
            let dark = outline.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return Self.faviconImage(image, backed: slot.isDark && dark)
        }
        // Not loaded yet: redraw this cell once it is.
        withObservationTracking {
            _ = slot.image
        } onChange: { [weak self, weak cell] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let cell, cell.representedKey == key, let n = self.cache[key] else { return }
                    self.setIcon(for: n, in: cell)
                }
            }
        }
        return nil
    }

    private static func faviconImage(_ image: NSImage, backed: Bool) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let clip = NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5)
            if backed {
                NSColor.white.withAlphaComponent(0.9).setFill()
                clip.fill()
                image.draw(in: rect.insetBy(dx: 2, dy: 2))
            } else {
                clip.addClip()
                image.draw(in: rect)
            }
            return true
        }
    }

    private static func emojiImage(_ emoji: String) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let s = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 13)])
            let size = s.size()
            s.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
    }

    // MARK: Inline editing

    private func renameSelection() {
        guard let n = selectedNodes().first, n.isEditable else { return }
        let row = outline.row(forItem: n)
        if row >= 0 { beginEditing(row: row, column: .name) }
    }

    /// Ends (and saves) an inline edit in progress, so starting another one never drops typed text.
    private func endInlineEdit() {
        guard editing != nil else { return }
        view.window?.makeFirstResponder(outline)
        if pendingReload { reload() }
    }

    func beginEditing(row: Int, column: Column) {
        endInlineEdit()
        guard let n = outline.item(atRow: row) as? EditorNode, n.isEditable, let b = n.bookmark else { return }
        if column == .address, b.isFolder { return }
        if column == .status { return }
        let col = outline.column(withIdentifier: column.id)
        guard col >= 0 else { return }
        outline.scrollRowToVisible(row)
        guard let cell = outline.view(atColumn: col, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }
        let original = column == .name ? b.title : (b.urlString ?? "")
        field.stringValue = original
        field.isEditable = true
        field.isSelectable = true
        editCancelled = false
        editing = Editing(field: field, key: n.key, column: column, original: original)
        view.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            if column == .address, original == Self.placeholderURL {
                editor.selectedRange = NSRange(location: (original as NSString).length, length: 0)
            } else {
                editor.selectAll(nil)
            }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let e = editing, control === e.field else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            editCancelled = true
            e.field.stringValue = e.original
            view.window?.makeFirstResponder(outline)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let e = editing, e.field === field else { return }
        editing = nil
        field.isEditable = false
        field.isSelectable = false
        let value = field.stringValue
        let movement = obj.userInfo?["NSTextMovement"] as? Int
        let cancelled = editCancelled
        let commit = !cancelled && value != e.original
        editCancelled = false
        let id = cache[e.key]?.bookmark?.id
        if commit, let id {
            switch e.column {
            case .name: store.rename(id, to: value)
            case .address: store.setURL(id, to: value)
            case .status: break
            }
        }
        // Continue to the address after naming a bookmark that has none yet (Tab always moves on).
        let isLink = cache[e.key]?.kind == .link
        let urlNow = id.flatMap { store.library.byID[$0]?.urlString }
        let next = e.column == .name && isLink && !cancelled
            && (movement == NSTextMovement.tab.rawValue || (movement == NSTextMovement.return.rawValue && urlNow == Self.placeholderURL))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reload()
            if next, let n = self.cache[e.key] {
                let row = self.outline.row(forItem: n)
                if row >= 0 { self.beginEditing(row: row, column: .address); return }
            }
            if self.editing == nil { self.view.window?.makeFirstResponder(self.outline) }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard q != query else { return }
        query = q
        reload()
    }

    // MARK: Actions

    @objc private func doubleClicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? EditorNode, let b = n.bookmark else { return }
        switch n.kind {
        case .link: model.safari.open(b)
        case .space, .folder:
            if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
        case .deleted: store.restore([b.id])
        case .deletedHeader: break
        }
    }

    @objc private func openItems(_ sender: NSMenuItem) {
        let links = targetNodes().compactMap(\.bookmark).filter { !$0.isFolder }
        if links.count == 1 { model.safari.open(links[0]) } else { links.forEach { model.safari.open($0, newTab: true) } }
    }

    @objc private func openInNewTabs(_ sender: NSMenuItem) {
        targetNodes().compactMap(\.bookmark).filter { !$0.isFolder }.forEach { model.safari.open($0, newTab: true) }
    }

    @objc private func openAllInTabs(_ sender: NSMenuItem) {
        guard let folder = targetNodes().first?.bookmark else { return }
        folder.children.filter { !$0.isFolder }.forEach { model.safari.open($0, newTab: true) }
    }

    @objc private func copyLinks(_ sender: Any?) {
        let urls = (sender is NSMenuItem && outline.clickedRow >= 0 ? targetNodes() : selectedNodes())
            .compactMap(\.bookmark?.urlString)
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.joined(separator: "\n"), forType: .string)
    }

    /// Edit ▸ Copy (⌘C) copies the selected bookmarks' links.
    @objc func copy(_ sender: Any?) { copyLinks(nil) }

    @objc private func toggleOnTop(_ sender: NSMenuItem) {
        let ids = targetNodes().compactMap(\.bookmark).filter { !$0.isFolder }.map(\.id)
        guard !ids.isEmpty else { return }
        if ids.allSatisfy(store.isOnTop) { store.removeFromTop(ids) } else { store.putOnTop(ids) }
    }

    @objc private func renameClicked(_ sender: NSMenuItem) {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        if row >= 0 { beginEditing(row: row, column: .name) }
    }

    @objc private func editAddressClicked(_ sender: NSMenuItem) {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        if row >= 0 { beginEditing(row: row, column: .address) }
    }

    @objc private func newBookmarkHere(_ sender: NSMenuItem) { newBookmark(near: contextNode()) }
    @objc private func newFolderHere(_ sender: NSMenuItem) { newFolder(near: contextNode()) }
    @objc private func newBookmarkFromToolbar(_ sender: Any?) { newBookmark(near: selectedNodes().last) }
    @objc private func newFolderFromToolbar(_ sender: Any?) { newFolder(near: selectedNodes().last) }

    @objc func newSpace(_ sender: Any?) {
        guard let id = store.createFolder(title: "New Space", in: BookmarkTree.rootID) else { return }
        reveal(id, edit: .name)
    }

    @objc func deleteSelection(_ sender: Any?) {
        let nodes = sender is NSMenuItem ? targetNodes() : selectedNodes()
        let keys = deletableKeys(of: nodes)
        guard !keys.isEmpty else { return }
        store.delete(keys)
    }

    @objc private func restoreClicked(_ sender: NSMenuItem) {
        let ids = targetNodes().filter { $0.kind == .deleted }.compactMap(\.bookmark?.id)
        if !ids.isEmpty { store.restore(ids) }
    }

    @objc private func toggleShowDeleted(_ sender: Any?) {
        setShowDeleted(!showDeleted)
    }

    @objc private func resetAllEdits(_ sender: Any?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Reset all Hop edits?"
        alert.informativeText = "Bookmarks and folders you made in Hop are removed, and renamed, moved or deleted Safari bookmarks go back to how Safari has them. You can undo this."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.store.resetAllEdits() }
        }
    }

    private func deletableKeys(of nodes: [EditorNode]) -> [String] {
        nodes.filter { ($0.kind == .link || $0.kind == .folder || $0.kind == .space) && $0.id != store.library.favoritesID }
            .map(\.id)
    }

    private func contextNode() -> EditorNode? {
        let row = outline.clickedRow
        return row >= 0 ? outline.item(atRow: row) as? EditorNode : selectedNodes().last
    }

    /// Where a new item goes: into a folder (at the end), or right after a bookmark.
    private func insertionPoint(near n: EditorNode?) -> (parent: String, index: Int?) {
        guard let n, let b = n.bookmark, n.isEditable else {
            return (store.library.favoritesID ?? BookmarkTree.rootID, nil)
        }
        if b.isFolder { return (b.id, nil) }
        let lib = store.library
        guard let parent = lib.parent(of: b.id) else { return (lib.favoritesID ?? BookmarkTree.rootID, nil) }
        let index = lib.children(of: parent).firstIndex { $0.id == b.id }.map { $0 + 1 }
        return (parent, index)
    }

    func newBookmark(near n: EditorNode?) {
        let (parent, index) = insertionPoint(near: n)
        let tab = model.safari.currentTab
        let isWeb = tab.map { $0.url.hasPrefix("http") } ?? false
        let url = isWeb ? tab!.url : Self.placeholderURL
        let title = isWeb ? (BookmarkTree.cleanPageTitle(tab!.title) ?? tab!.url.displayHost) : "New Bookmark"
        guard let id = store.createBookmark(title: title, url: url, in: parent, at: index) else { return }
        reveal(id, edit: .name)
    }

    func newFolder(near n: EditorNode?) {
        let (parent, index) = insertionPoint(near: n)
        guard let id = store.createFolder(title: "New Folder", in: parent, at: index) else { return }
        reveal(id, edit: .name)
    }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.identifier?.rawValue == "hop.editor.moreMenu" {
            let show = add(menu, showDeleted ? "Hide Deleted Bookmarks" : "Show Deleted Bookmarks", #selector(toggleShowDeleted(_:)))
            show.isEnabled = showDeleted || !store.library.deleted.isEmpty
            menu.addItem(.separator())
            add(menu, "Reset All Hop Edits…", #selector(resetAllEdits(_:))).isEnabled = !store.edits.isEmpty
            return
        }

        let nodes = targetNodes()
        let links = nodes.compactMap(\.bookmark).filter { !$0.isFolder && !nodes.contains(where: { $0.kind == .deleted }) }
        if outline.clickedRow < 0 || nodes.isEmpty {
            add(menu, "New Bookmark", #selector(newBookmarkHere(_:)))
            add(menu, "New Folder", #selector(newFolderHere(_:)))
            add(menu, "New Space", #selector(newSpace(_:)))
            return
        }
        if nodes.allSatisfy({ $0.kind == .deleted }) {
            add(menu, nodes.count == 1 ? "Restore" : "Restore \(nodes.count) Items", #selector(restoreClicked(_:)))
            if let u = nodes.first?.bookmark?.urlString, nodes.count == 1, !u.isEmpty {
                add(menu, "Copy Link", #selector(copyLinks(_:)))
            }
            return
        }
        let single = nodes.count == 1 ? nodes[0] : nil
        if !links.isEmpty {
            add(menu, links.count == 1 ? "Open" : "Open \(links.count) Bookmarks", #selector(openItems(_:)))
            add(menu, links.count == 1 ? "Open in New Tab" : "Open in New Tabs", #selector(openInNewTabs(_:)))
            add(menu, links.count == 1 ? "Copy Link" : "Copy Links", #selector(copyLinks(_:)))
            menu.addItem(.separator())
            let allOnTop = links.allSatisfy { store.isOnTop($0.id) }
            add(menu, allOnTop ? "Remove from Top" : "Show on Top", #selector(toggleOnTop(_:)))
            menu.addItem(.separator())
        } else if let s = single, s.bookmark?.isFolder == true, s.bookmark?.children.contains(where: { !$0.isFolder }) == true {
            add(menu, "Open All in Tabs", #selector(openAllInTabs(_:)))
            menu.addItem(.separator())
        }
        if let s = single, s.isEditable {
            add(menu, "Rename", #selector(renameClicked(_:)))
            if s.kind == .link { add(menu, "Edit Address", #selector(editAddressClicked(_:))) }
            menu.addItem(.separator())
        }
        add(menu, "New Bookmark", #selector(newBookmarkHere(_:)))
        add(menu, "New Folder", #selector(newFolderHere(_:)))
        if !deletableKeys(of: nodes).isEmpty {
            menu.addItem(.separator())
            add(menu, nodes.count == 1 ? "Delete" : "Delete \(nodes.count) Items", #selector(deleteSelection(_:)))
        }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): return selectedNodes().contains { $0.bookmark?.urlString != nil }
        case #selector(toggleShowDeleted(_:)): return showDeleted || !store.library.deleted.isEmpty
        case #selector(resetAllEdits(_:)): return !store.edits.isEmpty
        default: return menuItem.isEnabled
        }
    }

    // MARK: Drag & drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard editing == nil, let n = item as? EditorNode, n.isEditable, let b = n.bookmark else { return nil }
        let pb = NSPasteboardItem()
        pb.setString(b.id, forType: Self.nodeType)
        if let u = b.urlString {
            pb.setString(u, forType: .URL)
            pb.setString(u, forType: .string)
            pb.setString(b.title, forType: Self.urlNameType)
        }
        return pb
    }

    private func internalIDs(_ info: NSDraggingInfo) -> [String] {
        guard (info.draggingSource as? NSOutlineView) === outline else { return [] }
        return info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: Self.nodeType) } ?? []
    }

    private func externalLinks(_ info: NSDraggingInfo) -> [(url: String, title: String)] {
        let pb = info.draggingPasteboard
        func web(_ s: String) -> String? {
            guard let u = URLInput.url(from: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            return u.absoluteString
        }
        if let list = pb.propertyList(forType: Self.webURLsWithTitlesType) as? [[String]], list.count >= 2 {
            let pairs = zip(list[0], list[1]).compactMap { u, t in web(u).map { ($0, t) } }
            if !pairs.isEmpty { return pairs.map { ($0.0, $0.1.isEmpty ? $0.0.displayHost : $0.1) } }
        }
        return (pb.pasteboardItems ?? []).compactMap { item in
            guard let raw = item.string(forType: .URL) ?? item.string(forType: .string), let url = web(raw) else { return nil }
            let title = item.string(forType: Self.urlNameType).flatMap { $0.isEmpty ? nil : $0 } ?? url.displayHost
            return (url, title)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard editing == nil else { return [] }
        var target = item as? EditorNode
        var index = index
        if let t = target, t.kind == .deleted || t.kind == .deletedHeader { return [] }

        // Dropped onto a bookmark: insert right after it instead.
        if let t = target, t.kind == .link, index == NSOutlineViewDropOnItemIndex {
            guard let parent = t.parent, let pos = parent.children.firstIndex(of: t) else { return [] }
            target = parent
            index = pos + 1
            outlineView.setDropItem(parent, dropChildIndex: index)
        }
        // While searching, the outline doesn't show every child, so only "into a folder" is meaningful.
        if !query.isEmpty, index != NSOutlineViewDropOnItemIndex {
            guard let t = target, t.isEditable, t.bookmark?.isFolder == true else { return [] }
            outlineView.setDropItem(t, dropChildIndex: NSOutlineViewDropOnItemIndex)
            index = NSOutlineViewDropOnItemIndex
        }
        if target == nil {
            let realRoots = store.library.roots.count
            if index == NSOutlineViewDropOnItemIndex || index > realRoots {
                index = realRoots
                outlineView.setDropItem(nil, dropChildIndex: index)
            }
        }
        let parentID = target?.id ?? BookmarkTree.rootID

        let ids = internalIDs(info)
        if !ids.isEmpty {
            return ids.allSatisfy { store.canMove($0, to: parentID) } ? .move : []
        }
        guard parentID != BookmarkTree.rootID, parentID != store.library.liveFolderID, !externalLinks(info).isEmpty else { return [] }
        return .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let target = item as? EditorNode
        let parentID = target?.id ?? BookmarkTree.rootID
        let at: Int? = index == NSOutlineViewDropOnItemIndex ? nil : index
        let ids = internalIDs(info)
        var placed: [String] = []
        if !ids.isEmpty {
            guard store.move(ids, to: parentID, at: at) else { return false }
            placed = ids
        } else {
            for (i, link) in externalLinks(info).enumerated() {
                if let id = store.createBookmark(title: link.title, url: link.url, in: parentID, at: at.map { $0 + i }) {
                    placed.append(id)
                }
            }
            guard !placed.isEmpty else { return false }
        }
        if parentID != BookmarkTree.rootID {
            expanded.insert(parentID)
            saveExpanded()
        }
        reload()
        select(keys: placed)
        return true
    }
}
