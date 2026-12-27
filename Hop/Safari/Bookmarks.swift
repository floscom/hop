import AppKit
import Foundation
import Observation

/// One node of the bookmark tree the sidebar shows: either a folder or a link.
struct Bookmark: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let urlString: String?
    let children: [Bookmark]

    var isFolder: Bool { urlString == nil }
    var url: URL? { urlString.flatMap { URL(string: $0) } }
    var key: URLKey? { urlString.flatMap { URLKey($0) } }
    var host: String { urlString?.displayHost ?? "" }

    static func == (a: Bookmark, b: Bookmark) -> Bool { a.id == b.id && a.title == b.title && a.urlString == b.urlString && a.children == b.children }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// A space is a top-level bookmark folder shown as its own sidebar page (like Arc spaces).
struct Space: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let emoji: String?
    let symbol: String
    let folder: Bookmark
}

/// The bookmark tree (Safari's bookmarks with Hop's edits applied) plus lookup tables.
struct BookmarkLibrary: Sendable {
    var favorites: Bookmark?
    var favoritesID: String?
    /// Every top-level folder, including empty ones (the editor shows them all).
    var roots: [Bookmark] = []
    /// Top-level folders shown as spaces.
    var spaces: [Space] = []
    var byID: [String: Bookmark] = [:]
    var parentOf: [String: String] = [:]
    var pathOf: [String: String] = [:]
    /// Exact URL key (`URLKey.full`) → bookmark id, first one wins.
    var exact: [String: String] = [:]
    var links: [Bookmark] = []
    /// Items made in Hop (they exist only on this Mac).
    var hopItems: Set<String> = []
    /// Safari items renamed, re-addressed or moved in Hop.
    var editedItems: Set<String> = []
    /// Safari items deleted in Hop, which can be restored.
    var deleted: [Bookmark] = []
    /// Bookmarks shown as tiles at the top of the sidebar (hidden from their folder's list there).
    var top: [Bookmark] = []
    var topIDs: Set<String> = []
    /// The folder a service fills (see `LiveFolder`), unless the user deleted it.
    var liveFolderID: String?

    static let empty = BookmarkLibrary()

    /// Items of the live folder come and go by themselves, so they can't be edited.
    func isLiveItem(_ id: String) -> Bool { liveFolderID != nil && parentOf[id] == liveFolderID }

    func ancestors(of id: String) -> [String] {
        var out: [String] = []
        var cur = parentOf[id]
        while let c = cur { out.append(c); cur = parentOf[c] }
        return out
    }

    /// Folder an item lives in; `BookmarkTree.rootID` for spaces.
    func parent(of id: String) -> String? {
        if let p = parentOf[id] { return p }
        return roots.contains { $0.id == id } ? BookmarkTree.rootID : nil
    }

    func children(of folder: String) -> [Bookmark] {
        folder == BookmarkTree.rootID ? roots : (byID[folder]?.children ?? [])
    }
}

enum BookmarkParser {
    static func parse(data: Data) throws -> SafariBookmarks {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return .empty
        }
        let top = (root["Children"] as? [[String: Any]]) ?? []

        var favorites: RawBookmark?
        var menu: RawBookmark?
        var others: [RawBookmark] = []
        var looseLinks: [RawBookmark] = []

        for dict in top {
            let rawTitle = dict["Title"] as? String ?? ""
            if rawTitle.hasPrefix("com.apple.") || rawTitle == "History" { continue }
            guard let node = node(dict) else { continue }
            switch rawTitle {
            case "BookmarksBar": favorites = RawBookmark(id: node.id, title: "Favorites", url: nil, children: node.children)
            case "BookmarksMenu": menu = RawBookmark(id: node.id, title: "Bookmarks Menu", url: nil, children: node.children)
            default:
                if node.isFolder { others.append(node) } else { looseLinks.append(node) }
            }
        }

        var out = SafariBookmarks()
        if let favorites { out.roots.append(favorites); out.favoritesID = favorites.id }
        out.roots += others
        if let menu { out.roots.append(menu); out.menuID = menu.id }
        if !looseLinks.isEmpty {
            out.roots.append(RawBookmark(id: SafariBookmarks.looseID, title: "Other Bookmarks", url: nil, children: looseLinks))
        }
        return out
    }

    private static func node(_ dict: [String: Any]) -> RawBookmark? {
        if (dict["ShouldOmitFromUI"] as? Bool) == true { return nil }
        let id = dict["WebBookmarkUUID"] as? String ?? UUID().uuidString
        switch dict["WebBookmarkType"] as? String {
        case "WebBookmarkTypeLeaf":
            guard let url = dict["URLString"] as? String, !url.isEmpty else { return nil }
            let title = (dict["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
            return RawBookmark(id: id, title: title, url: url, children: [])
        case "WebBookmarkTypeList":
            let kids = (dict["Children"] as? [[String: Any]] ?? []).compactMap(node)
            return RawBookmark(id: id, title: dict["Title"] as? String ?? "", url: nil, children: kids)
        default:
            return nil
        }
    }
}

/// Loads Safari's Bookmarks.plist (reloading whenever Safari or iCloud changes it) and applies Hop's own edits.
/// Hop never writes Safari's file; see `BookmarkEdits`.
@MainActor
@Observable
final class BookmarkStore {
    enum Access: Equatable { case unknown, ok, needsFullDiskAccess, missing, failed(String) }

    private(set) var library: BookmarkLibrary = .empty
    private(set) var access: Access = .unknown
    private(set) var generation = 0
    private(set) var edits = BookmarkEdits()

    /// Shared by the sidebar and the bookmark editor.
    @ObservationIgnored let undoManager = UndoManager()
    /// Called with the undo action name after each new edit (not for undo/redo).
    @ObservationIgnored var onCommit: ((String) -> Void)?
    /// Called after every change to `library`.
    @ObservationIgnored var onRebuild: (() -> Void)?
    /// A folder filled by a service, shown among the bookmarks.
    @ObservationIgnored var live: LiveFolder? { didSet { if live != oldValue { rebuild() } } }

    @ObservationIgnored private var safari: SafariBookmarks = .empty
    @ObservationIgnored private var raw: [String: (title: String, url: String?, parent: String)] = [:]
    @ObservationIgnored private var learned: [String: String]
    @ObservationIgnored private var persistEdits = true
    @ObservationIgnored private let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Safari/Bookmarks.plist")
    @ObservationIgnored private let editsURL: URL
    @ObservationIgnored private var lastModified: Date?
    @ObservationIgnored private var dirSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var debounce: DispatchWorkItem?
    @ObservationIgnored private let queue = DispatchQueue(label: "hop.bookmarks", qos: .utility)

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hop")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        editsURL = support.appendingPathComponent("BookmarkEdits.json")
        // Drop stored titles that are only placeholders ("Untitled", a failed load…).
        let stored = UserDefaults.standard.dictionary(forKey: "learnedTitles") as? [String: String] ?? [:]
        learned = stored.filter { BookmarkTree.cleanPageTitle($0.value) == $0.value }
        if learned.count != stored.count, persistEdits { UserDefaults.standard.set(learned, forKey: "learnedTitles") }
        if let data = try? Data(contentsOf: editsURL) {
            do { edits = try JSONDecoder().decode(BookmarkEdits.self, from: data) } catch {
                log.error("Bookmark edits unreadable, keeping a copy: \(error.localizedDescription, privacy: .public)")
                try? FileManager.default.copyItem(at: editsURL, to: editsURL.appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970))"))
            }
        }
        undoManager.levelsOfUndo = 50
        undoManager.groupsByEvent = false
    }

    func start() {
        reload(force: true)
        // Safety net: a slow mtime check in case a directory event is missed,
        // and the retry path while Full Disk Access has not been granted yet.
        // (A stat() every few seconds; the file is only re-read when its modification date changes.)
        retryTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(force: false) }
        }
        retryTimer?.tolerance = 1.5
    }

    func reload(force: Bool) {
        let url = fileURL
        let last = force ? nil : lastModified
        queue.async { [weak self] in
            let result: Result<(SafariBookmarks, Date?)?, Error>
            do {
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let mtime = attrs?[.modificationDate] as? Date
                if let last, let mtime, last == mtime {
                    result = .success(nil)
                } else {
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    result = .success((try BookmarkParser.parse(data: data), mtime))
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(result) }
            }
        }
    }

    private func apply(_ result: Result<(SafariBookmarks, Date?)?, Error>) {
        switch result {
        case .success(nil):
            access = .ok
        case .success(let value?):
            lastModified = value.1
            access = .ok
            if value.0 != safari {
                setSafari(value.0)
                log.info("Loaded Safari bookmarks: \(self.library.links.count) links, \(self.library.spaces.count) spaces")
            }
            startWatching()
        case .failure(let error as NSError):
            log.error("Reading Safari bookmarks failed: \(error.domain) \(error.code)")
            if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError {
                access = .missing
            } else if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError
                        || (error.underlyingErrors.first as NSError?)?.code == Int(EPERM) {
                access = .needsFullDiskAccess
            } else {
                access = .failed(error.localizedDescription)
            }
        }
    }

    private func setSafari(_ s: SafariBookmarks) {
        safari = s
        var r: [String: (title: String, url: String?, parent: String)] = [:]
        func walk(_ n: RawBookmark, parent: String) {
            r[n.id] = (n.title, n.url, parent)
            n.children.forEach { walk($0, parent: n.id) }
        }
        s.roots.forEach { walk($0, parent: BookmarkTree.rootID) }
        raw = r
        rebuild()
    }

    /// How many Favorites are tiles before the user picks their own (from the old "Featured tiles" setting).
    var defaultTopCount = 4 {
        didSet { if defaultTopCount != oldValue { rebuild() } }
    }

    private func rebuild() {
        library = BookmarkTree.build(safari: safari, edits: edits, learned: learned, defaultTop: defaultTopCount, live: live)
        generation &+= 1
        onRebuild?()
    }

    private func startWatching() {
        guard dirSource == nil else { return }
        let dir = fileURL.deletingLastPathComponent().path
        let fd = open(dir, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
    }

    #if DEBUG
    func injectForSnapshot(_ s: SafariBookmarks, edits e: BookmarkEdits = BookmarkEdits()) {
        persistEdits = false
        edits = e
        access = .ok
        setSafari(s)
    }
    #endif

    private func scheduleReload() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reload(force: false) }
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: - Editing (Hop's own layer)

    var menuID: String? { safari.menuID }
    var safariPrints: [String: String] { SyncIDs.prints(safari.roots, favorites: safari.favoritesID, menu: safari.menuID) }

    /// Takes over edits made on another Mac. Undo goes, because it would take theirs back too.
    func adopt(_ next: BookmarkEdits) {
        guard next != edits else { return }
        edits = next
        undoManager.removeAllActions()
        rebuild()
        save()
    }

    func isHopItem(_ id: String) -> Bool { edits.created[id] != nil }

    /// True for a Safari bookmark that Safari never gave a name (Hop names it after the page).
    func isUnnamed(_ id: String) -> Bool {
        guard edits.titles[id] == nil else { return false }
        if let c = edits.created[id] { return BookmarkTree.isUnnamed(c.title, url: c.url) }
        guard let r = raw[id], r.url != nil else { return false }
        return BookmarkTree.isUnnamed(r.title, url: edits.urls[id] ?? r.url)
    }

    @discardableResult
    func createBookmark(title: String, url: String, in parent: String, at index: Int? = nil) -> String? {
        guard let parent = folderForNewItem(parent, isFolder: false) else { return nil }
        let id = "hop-" + UUID().uuidString
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        commit("New Bookmark") { e in
            e.created[id] = .init(title: t, url: Self.normalizedURL(url), created: Date())
            e.parents[id] = parent
            insert([id], into: parent, at: index, edits: &e)
        }
        return id
    }

    @discardableResult
    func createFolder(title: String = "New Folder", in parent: String, at index: Int? = nil) -> String? {
        guard let parent = folderForNewItem(parent, isFolder: true) else { return nil }
        let id = "hop-" + UUID().uuidString
        commit(parent == BookmarkTree.rootID ? "New Space" : "New Folder") { e in
            e.created[id] = .init(title: title, url: nil, created: Date())
            e.parents[id] = parent
            var at = index
            if at == nil, parent == BookmarkTree.rootID {
                // New spaces go before Bookmarks Menu / Other Bookmarks.
                let roots = library.roots.map(\.id)
                at = roots.firstIndex { $0 == safari.menuID || $0 == SafariBookmarks.looseID } ?? roots.count
            }
            insert([id], into: parent, at: at, edits: &e)
        }
        return id
    }

    func rename(_ id: String, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, library.byID[id]?.title != t, !library.isLiveItem(id) else { return }
        commit("Rename") { e in
            if e.created[id] != nil {
                e.created[id]!.title = t
            } else {
                e.titles[id] = (raw[id]?.title == t) ? nil : t
            }
        }
    }

    func setURL(_ id: String, to url: String) {
        let u = Self.normalizedURL(url)
        guard !u.isEmpty, library.byID[id]?.isFolder == false, library.byID[id]?.urlString != u, !library.isLiveItem(id) else { return }
        commit("Change Address") { e in
            if e.created[id] != nil {
                e.created[id]!.url = u
            } else {
                e.urls[id] = (raw[id]?.url == u) ? nil : u
            }
        }
        // A title learned from the old page doesn't describe the new one.
        if learned.removeValue(forKey: id) != nil {
            if persistEdits { UserDefaults.standard.set(learned, forKey: "learnedTitles") }
            rebuild()
        }
    }

    func canMove(_ id: String, to parent: String) -> Bool {
        guard let node = library.byID[id], !library.isLiveItem(id), parent != library.liveFolderID else { return false }
        if parent == BookmarkTree.rootID { return node.isFolder && id != library.liveFolderID }
        guard id != parent, library.byID[parent]?.isFolder == true else { return false }
        return !library.ancestors(of: parent).contains(id)
    }

    /// Moves items into `parent` at `index` (counted in the folder's current children, as shown).
    /// `offTop` also takes them off the top tiles (they were dragged from there into the list).
    @discardableResult
    func move(_ ids: [String], to parent: String, at index: Int? = nil, offTop: Bool = false) -> Bool {
        var seen = Set<String>()
        let ids = ids.filter { seen.insert($0).inserted && canMove($0, to: parent) }
        guard !ids.isEmpty else { return false }
        commit(ids.count == 1 ? "Move" : "Move \(ids.count) Items") { e in
            if offTop { e.top = (e.top ?? library.top.map(\.id)).filter { !ids.contains($0) } }
            for id in ids {
                if let old = library.parent(of: id), old != parent { e.orders[old]?.removeAll { $0 == id } }
                if e.created[id] == nil, raw[id]?.parent == parent { e.parents[id] = nil } else { e.parents[id] = parent }
            }
            insert(ids, into: parent, at: index, edits: &e)
        }
        return true
    }

    func delete(_ ids: [String]) {
        let ids = ids.filter { library.byID[$0] != nil && $0 != safari.favoritesID && !library.isLiveItem($0) }
        guard !ids.isEmpty else { return }
        let name = ids.count == 1 ? "Delete “\(library.byID[ids[0]]?.title ?? "")”" : "Delete \(ids.count) Items"
        commit(name) { e in
            for id in ids { remove(id, edits: &e) }
        }
    }

    func restore(_ ids: [String]) {
        commit(ids.count == 1 ? "Restore" : "Restore \(ids.count) Items") { e in e.removed.subtract(ids) }
    }

    /// Brings the live folder back after it was deleted.
    func restoreLiveFolder() {
        guard let id = live?.id, library.liveFolderID == nil else { return }
        commit("Restore") { e in
            e.removed.remove(id)
            // The folder it was in may be gone too; then it starts out in Favorites again.
            if let p = e.parents[id], library.byID[p] == nil { e.parents[id] = nil }
        }
    }

    func resetAllEdits() {
        commit("Reset Hop Edits", fixTop: false) { $0 = BookmarkEdits() }
    }

    // MARK: On top

    func isOnTop(_ id: String) -> Bool { library.topIDs.contains(id) }

    /// Puts bookmarks on top (or reorders them there), at `index` counted in the tiles as shown.
    func putOnTop(_ ids: [String], at index: Int? = nil) {
        var seen = Set<String>()
        let ids = ids.filter { library.byID[$0]?.isFolder == false && !library.isLiveItem($0) && seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        let reorder = ids.allSatisfy(library.topIDs.contains)
        commit(reorder ? "Reorder Top" : "Show on Top") { e in
            let shown = library.top.map(\.id)
            // Deleted bookmarks keep their place in the stored list, so restoring one puts it back on top.
            let hidden = (e.top ?? shown).filter { !library.topIDs.contains($0) }
            let moving = Set(ids)
            var list = shown.filter { !moving.contains($0) }
            var at = index ?? list.count
            if let index { at = index - shown.prefix(max(0, min(index, shown.count))).filter { moving.contains($0) }.count }
            list.insert(contentsOf: ids, at: max(0, min(at, list.count)))
            e.top = list + hidden.filter { !moving.contains($0) }
        }
    }

    func removeFromTop(_ ids: [String]) {
        let ids = Set(ids.filter(library.topIDs.contains))
        guard !ids.isEmpty else { return }
        commit("Remove from Top") { e in e.top = (e.top ?? library.top.map(\.id)).filter { !ids.contains($0) } }
    }

    /// Several edits as one Undo step.
    func batch(_ actionName: String, _ body: () -> Void) {
        undoManager.beginUndoGrouping()
        body()
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    /// Names a bookmark Safari never named after its page title (seen in its tab); a later title replaces it.
    func learnTitle(_ pageTitle: String, for id: String) {
        // Still unnamed by Safari or the user, so a newer page title replaces the one learned before.
        guard isUnnamed(id), let t = BookmarkTree.cleanPageTitle(pageTitle), learned[id] != t else { return }
        learned[id] = t
        if persistEdits { UserDefaults.standard.set(learned, forKey: "learnedTitles") }
        rebuild()
    }

    // MARK: Helpers

    private func folderForNewItem(_ parent: String, isFolder: Bool) -> String? {
        // Nothing can be added to the live folder, so it goes next to it.
        if let live = library.liveFolderID, parent == live || library.isLiveItem(parent) { return library.parent(of: live) }
        if parent == BookmarkTree.rootID { return isFolder ? parent : library.favoritesID ?? library.roots.first?.id }
        if library.byID[parent]?.isFolder == true { return parent }
        // A link was given: use its folder.
        return library.parent(of: parent).flatMap { $0 == BookmarkTree.rootID && !isFolder ? nil : $0 }
    }

    private func insert(_ ids: [String], into parent: String, at index: Int?, edits e: inout BookmarkEdits) {
        let current = library.children(of: parent).map(\.id)
        let moving = Set(ids)
        var list = current.filter { !moving.contains($0) }
        var at = index ?? list.count
        if let index { at = index - current.prefix(max(0, min(index, current.count))).filter { moving.contains($0) }.count }
        list.insert(contentsOf: ids, at: max(0, min(at, list.count)))
        e.orders[parent] = list
    }

    private func remove(_ id: String, edits e: inout BookmarkEdits) {
        if e.created[id] != nil {
            // Hop items go away (Undo brings them back); Safari items inside are hidden with them.
            for child in library.byID[id]?.children ?? [] { remove(child.id, edits: &e) }
            e.created[id] = nil; e.parents[id] = nil; e.titles[id] = nil; e.urls[id] = nil; e.orders[id] = nil
            e.top?.removeAll { $0 == id }
        } else {
            e.removed.insert(id)
        }
    }

    /// `fixTop`: from the first edit made in Hop on, the top tiles are the user's own list, so moving or adding
    /// favorites never changes them by itself.
    private func commit(_ actionName: String, fixTop: Bool = true, _ change: (inout BookmarkEdits) -> Void) {
        var next = edits
        change(&next)
        guard next != edits else { return }
        if fixTop, edits.top == nil, next.top == nil {
            // Apply the change again on top of the fixed list (changes are pure, so this is the same edit).
            next = edits
            next.top = library.top.map(\.id)
            change(&next)
        }
        replaceEdits(with: next, actionName: actionName)
    }

    private func replaceEdits(with next: BookmarkEdits, actionName: String) {
        let before = edits
        // One undo step per edit, even when several happen in one event (or outside any event, e.g. after a drop).
        let group = !undoManager.isUndoing && !undoManager.isRedoing
        if group { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.replaceEdits(with: before, actionName: actionName) }
        }
        undoManager.setActionName(actionName)
        if group { undoManager.endUndoGrouping() }
        edits = next
        rebuild()
        save()
        if group { onCommit?(actionName) }
    }

    /// Waits for pending writes of the edits file (called before Hop quits).
    func flush() {
        queue.sync {}
    }

    private func save() {
        guard persistEdits else { return }
        let data = try? JSONEncoder().encode(edits)
        let url = editsURL
        queue.async {
            do { try data?.write(to: url, options: .atomic) } catch {
                log.error("Saving bookmark edits failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func normalizedURL(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return URLInput.url(from: t)?.absoluteString ?? t
    }
}
