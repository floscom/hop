import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Root object shared by all windows.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let prefs = Preferences.shared
    let bookmarks = BookmarkStore()
    let safari = SafariController()
    @ObservationIgnored lazy var sync = CloudSync(prefs: prefs, bookmarks: bookmarks)
    @ObservationIgnored lazy var tabSharing = TabSharing(sync: sync, safari: safari)
    let pulls = PullRequests()
    let repos = Repositories()
    @ObservationIgnored lazy var search = SearchModel(safari: safari, store: bookmarks, repos: repos)
    let ui = SidebarState()
    let pager = SpacePager()

    /// Set by the AppDelegate so views can trigger window-level actions.
    @ObservationIgnored var actions = Actions()

    struct Actions {
        var toggleSidebarMode: () -> Void = {}
        var showSearch: (_ editing: TrackedTab?) -> Void = { _ in }
        var showSettings: () -> Void = {}
        var showEditor: (_ select: String?, _ editAddress: Bool) -> Void = { _, _ in }
        var renameInEditor: (_ id: String) -> Void = { _ in }
        /// Lets the sidebar take keyboard focus (for renaming in place), and hands it back to Safari.
        var focusSidebar: (_ on: Bool) -> Void = { _ in }
        /// Screen area right of the sidebar, in AppKit screen coordinates, for tiling Safari windows.
        var sideBySideArea: () -> CGRect? = { nil }
    }

    /// Set by the sidebar. Hop doesn't poll for a sidebar that's hidden.
    @ObservationIgnored var isSidebarVisible = false {
        didSet {
            safari.isVisible = isSidebarVisible
            updateGitHub()
        }
    }

    var currentSpace: Space? {
        let spaces = visibleSpaces
        return spaces.first { $0.id == prefs.selectedSpaceID } ?? spaces.first
    }

    var visibleSpaces: [Space] {
        bookmarks.library.spaces.filter { !prefs.hiddenSpaces.contains($0.id) }
    }

    /// Bookmarks shown as tiles at the top of the sidebar.
    var topBookmarks: [Bookmark] { bookmarks.library.top }
    /// Drop target id for the top tiles (not a folder).
    static let topID = "hop.top"

    init() {
        pager.attach(self)
    }

    func start() {
        bookmarks.defaultTopCount = prefs.featuredCount
        connectGitHub()
        bookmarks.start()
        sync.start()
        tabSharing.start()
        safari.learnTitle = { [weak self] title, id in self?.bookmarks.learnTitle(title, for: id) }
        // A later edit makes the undo toast stale.
        bookmarks.onCommit = { [weak self] name in
            guard let self, let toast = self.ui.toast, toast.undoName != name else { return }
            self.ui.hideToast()
        }
        safari.start { [weak self] in self?.bookmarks.library ?? .empty }
    }

    // MARK: GitHub

    /// Shows the user's pull requests as a folder among the bookmarks. While that folder is there,
    /// the search has their repositories too.
    func connectGitHub() {
        bookmarks.live = LiveFolder(id: PullRequests.folderID, title: "Pull Requests")
        pulls.onChange = { [weak self] list in self?.bookmarks.live?.items = list.map(\.bookmark) }
        bookmarks.onRebuild = { [weak self] in self?.updateGitHub() }
    }

    private func updateGitHub() {
        let isOn = bookmarks.library.liveFolderID != nil
        pulls.isVisible = isSidebarVisible && isOn
        repos.isEnabled = isOn
    }

    /// Asks GitHub for everything again, with the login gh has now.
    func reloadGitHub() {
        GitHubLogin.shared.forget()
        pulls.refresh()
        repos.refresh(force: true)
    }

    // MARK: Split View

    /// Bookmarks and tabs to put side by side: the selection, or just `item` when it isn't selected.
    func sideBySideItems(including item: SidebarItem?) -> [SidebarItem] {
        if let item, !ui.selection.contains(item) { return [] }
        return ui.selection
    }

    /// How many of `items` can go into Split View (links and tabs; folders can't).
    func splitEntryCount(_ items: [SidebarItem]) -> Int { splitEntries(items).count }

    private func splitEntries(_ items: [SidebarItem]) -> [SafariController.SplitEntry] {
        let lib = bookmarks.library
        let allTabs = safari.windows.flatMap(\.tabs)
        return items.compactMap { item in
            switch item {
            case .bookmark(let id):
                guard let b = lib.byID[id], let url = b.urlString else { return nil }
                return .init(url: url, tab: safari.ownedTabs[id]?.first, owner: id)
            case .tab(let uid):
                guard let t = allTabs.first(where: { $0.uid == uid }) else { return nil }
                return .init(url: t.url, tab: t, owner: t.owner)
            }
        }
    }

    /// Opens 2–4 bookmarks or tabs in Safari windows tiled next to each other, right of the sidebar.
    func openSideBySide(_ items: [SidebarItem]) {
        let entries = Array(splitEntries(items).prefix(4))
        guard entries.count >= 2, let area = actions.sideBySideArea() else { return }
        safari.openSideBySide(entries, in: area)
        ui.clearSelection()
    }

    // MARK: Bookmark editing from the sidebar

    /// Folder new items go to when added "here": the folder itself, or a bookmark's folder, or the current space.
    func targetFolder(for id: String?) -> String? {
        let lib = bookmarks.library
        if let id, let b = lib.byID[id] { return b.isFolder ? id : lib.parent(of: id) }
        return currentSpace?.id
    }

    func bookmarkTab(_ tab: TrackedTab, in folder: String?, at index: Int? = nil) {
        if folder == Self.topID { return putTabOnTop(tab, at: index) }
        guard let folder = folder ?? currentSpace?.id, tab.url.hasPrefix("http") || tab.url.hasPrefix("file") else { return }
        let title = BookmarkTree.cleanPageTitle(tab.title) ?? ""
        if let id = bookmarks.createBookmark(title: title, url: tab.url, in: folder, at: index) {
            safari.assignOwner(id, to: tab)
        }
    }

    /// A tab's bookmark goes on top; a tab without one is bookmarked (in Favorites) first.
    func putTabOnTop(_ tab: TrackedTab, at index: Int? = nil) {
        if let owner = tab.owner, bookmarks.library.byID[owner] != nil { return bookmarks.putOnTop([owner], at: index) }
        guard tab.url.hasPrefix("http") || tab.url.hasPrefix("file") else { return }
        bookmarks.batch("Show on Top") {
            let title = BookmarkTree.cleanPageTitle(tab.title) ?? ""
            guard let id = bookmarks.createBookmark(title: title, url: tab.url, in: BookmarkTree.rootID) else { return }
            bookmarks.putOnTop([id], at: index)
            safari.assignOwner(id, to: tab)
        }
    }

    /// Shows the bookmark (and the other selected ones) on top, or takes them off.
    func toggleOnTop(_ id: String) {
        let ids = targets(for: id).filter { bookmarks.library.byID[$0]?.isFolder == false }
        if bookmarks.isOnTop(id) { bookmarks.removeFromTop(ids) } else { bookmarks.putOnTop(ids) }
        ui.clearSelection()
    }

    func newFolder(in folder: String?, at index: Int? = nil) {
        guard let folder = folder ?? currentSpace?.id, let id = bookmarks.createFolder(in: folder, at: index) else { return }
        prefs.expandedFolders.insert(folder)
        startRename(id)
    }

    func newSpace() {
        guard let id = bookmarks.createFolder(title: "New Space", in: BookmarkTree.rootID) else { return }
        prefs.hiddenSpaces.remove(id)
        if let space = visibleSpaces.first(where: { $0.id == id }) { pager.slide(to: space) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            MainActor.assumeIsolated { self?.startRename(id) }
        }
    }

    /// Renames in place: makes sure the row is on screen (its space shown, its folders open) first.
    /// Featured tiles and anything that can't be shown are renamed in the bookmark editor instead.
    func startRename(_ id: String) {
        guard ui.renamingID != id else { return }
        let lib = bookmarks.library
        let spaceID = lib.ancestors(of: id).last ?? id
        guard !bookmarks.isOnTop(id), let space = visibleSpaces.first(where: { $0.id == spaceID }) else {
            actions.renameInEditor(id)
            return
        }
        for a in lib.ancestors(of: id) where a != spaceID { prefs.expandedFolders.insert(a) }
        let delay: Double
        if currentSpace?.id != spaceID { pager.slide(to: space); delay = 0.45 } else { delay = 0 }
        // After the context menu that asked for it has closed, so the panel keeps key status.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ui.renameFieldID = nil
                self.actions.focusSidebar(true)
                self.ui.renamingID = id
                // If no field showed up (row not rendered), don't leave the sidebar holding the keyboard.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.ui.renamingID == id, self.ui.renameFieldID != id else { return }
                        self.ui.renamingID = nil
                        self.actions.focusSidebar(false)
                        self.actions.renameInEditor(id)
                    }
                }
            }
        }
    }

    func finishRename(_ id: String, title: String?) {
        // Saved even when another rename has already started (the field went away because of it).
        if let title { bookmarks.rename(id, to: title) }
        guard ui.renamingID == id else { return }
        ui.renamingID = nil
        actions.focusSidebar(false)
    }

    func delete(_ ids: [String]) {
        let lib = bookmarks.library
        let names = ids.compactMap { lib.byID[$0]?.title }
        guard !names.isEmpty else { return }
        bookmarks.delete(ids)
        ui.selection.removeAll { if case .bookmark(let id) = $0 { return ids.contains(id) } else { return false } }
        ui.showToast(names.count == 1 ? "Deleted “\(names[0])”" : "Deleted \(names.count) items", undoName: bookmarks.undoManager.undoActionName)
    }

    // MARK: Clicks, drags & drops in the sidebar

    /// Shift-click adds to (or removes from) the selection; a plain click clears it and runs `action`.
    func click(_ item: SidebarItem, action: () -> Void) {
        if NSEvent.modifierFlags.contains(.shift) {
            withAnimation(.snappy(duration: 0.15)) { ui.toggle(item) }
            return
        }
        ui.clearSelection()
        action()
    }

    func dragProvider(for bookmark: Bookmark) -> NSItemProvider {
        // A pull request can't leave its folder, so it's dragged as a plain link: dropped on a folder, it becomes a bookmark.
        let isLive = bookmarks.library.isLiveItem(bookmark.id)
        return provider(isLive ? nil : .bookmark(bookmark.id), id: bookmark.id, url: bookmark.url, name: bookmark.title)
    }

    func dragProvider(for tab: TrackedTab) -> NSItemProvider {
        provider(.tab(tab.uid), id: String(tab.uid), url: URL(string: tab.url), name: tab.displayTitle)
    }

    private func provider(_ item: SidebarItem?, id: String, url: URL?, name: String) -> NSItemProvider {
        ui.dragging = item
        let p = NSItemProvider()
        if item != nil {
            p.registerDataRepresentation(forTypeIdentifier: UTType.hopItem.identifier, visibility: .ownProcess) { done in
                done(Data(id.utf8), nil)
                return nil
            }
        }
        // Also a plain link, so bookmarks and tabs can be dropped into Safari or other apps.
        if let url { p.registerObject(url as NSURL, visibility: .all) }
        p.suggestedName = name
        return p
    }

    /// Applies a drop into `parent` at `index`. Returns false when nothing could be used.
    func handleDrop(_ providers: [NSItemProvider], isInternal: Bool, into parent: String, at index: Int?) -> Bool {
        if isInternal, let item = ui.dragging {
            ui.dragging = nil
            switch item {
            case .bookmark(let id):
                if parent == Self.topID {
                    let ids = targets(for: id).filter { bookmarks.library.byID[$0]?.isFolder == false }
                    guard !ids.isEmpty else { return false }
                    bookmarks.putOnTop(ids, at: index)
                    return true
                }
                // Dropped into the list: off the tiles, into the folder.
                return bookmarks.move(targets(for: id), to: parent, at: index, offTop: true)
            case .tab(let uid):
                guard let tab = safari.windows.flatMap(\.tabs).first(where: { $0.uid == uid }) else { return false }
                let tabs = ui.selection.contains(.tab(uid))
                    ? ui.selection.compactMap { s -> TrackedTab? in if case .tab(let u) = s { safari.windows.flatMap(\.tabs).first { $0.uid == u } } else { nil } }
                    : [tab]
                bookmarks.batch(parent == Self.topID ? "Show on Top" : "Add Bookmarks") {
                    for (k, t) in tabs.enumerated() { bookmarkTab(t, in: parent, at: index.map { $0 + k }) }
                }
                ui.clearSelection()
                return true
            }
        }
        // Links from other apps (Safari's address bar, a link on a page, …): load them all, then add them in order.
        let links = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !links.isEmpty else { return false }
        final class Box: @unchecked Sendable { var urls: [URL?] = [] }
        let box = Box()
        box.urls = Array(repeating: nil, count: links.count)
        let names = links.map(\.suggestedName)
        let group = DispatchGroup()
        let lock = NSLock()
        for (k, p) in links.enumerated() {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                lock.lock(); box.urls[k] = url; lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                let onTop = parent == Self.topID
                self.bookmarks.batch(onTop ? "Show on Top" : "Add Bookmarks") {
                    var at = index
                    for (k, url) in box.urls.enumerated() {
                        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
                        let title = names[k].flatMap { BookmarkTree.cleanPageTitle($0) } ?? ""
                        if onTop {
                            // New tiles live in Favorites.
                            if let id = self.bookmarks.createBookmark(title: title, url: url.absoluteString, in: BookmarkTree.rootID) {
                                self.bookmarks.putOnTop([id], at: at)
                            }
                        } else {
                            _ = self.bookmarks.createBookmark(title: title, url: url.absoluteString, in: parent, at: at)
                        }
                        at = at.map { $0 + 1 }
                    }
                }
            }
        }
        return true
    }

    /// Bookmark ids an edit applies to: the whole selection when `id` is part of it (without pull requests in it).
    func targets(for id: String) -> [String] {
        guard ui.selection.contains(.bookmark(id)) else { return [id] }
        return ui.selection.compactMap { if case .bookmark(let b) = $0, !bookmarks.library.isLiveItem(b) { b } else { nil } }
    }
}

enum SystemSettings {
    static func openFullDiskAccess() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    static func openAutomation() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    private static func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}
