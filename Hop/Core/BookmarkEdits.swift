import Foundation

/// Hop's own bookmark edits, layered on top of Safari's bookmarks.
///
/// Safari's bookmarks sync through iCloud (CloudKit), and only Safari itself can change them without
/// confusing that sync. So Hop never writes Safari's file: everything the user creates, renames, moves or
/// deletes in Hop lives here and stays on this Mac. Items are keyed by Safari's `WebBookmarkUUID`, so edits
/// survive Safari (or iCloud) changing the underlying bookmarks.
struct BookmarkEdits: Codable, Equatable, Sendable {
    /// A bookmark or folder made in Hop. `url == nil` means folder.
    struct Node: Codable, Equatable, Sendable {
        var title: String
        var url: String?
        var created: Date
    }

    /// Bookmarks and folders made in Hop.
    var created: [String: Node] = [:]
    /// New titles for Safari items.
    var titles: [String: String] = [:]
    /// New addresses for Safari bookmarks.
    var urls: [String: String] = [:]
    /// Item → folder it lives in (moved Safari items, and every Hop item). `BookmarkTree.rootID` = top level.
    var parents: [String: String] = [:]
    /// Folder → custom order of its children.
    var orders: [String: [String]] = [:]
    /// Safari items deleted in Hop.
    var removed: Set<String> = []
    /// Bookmarks shown as tiles at the top of the sidebar, in order. `nil` until the first edit made in Hop;
    /// until then the first bookmarks in Safari's Favorites are the tiles.
    var top: [String]?

    var isEmpty: Bool { self == BookmarkEdits() }
}

/// A node of Safari's bookmark file, before Hop's edits.
struct RawBookmark: Sendable, Equatable {
    let id: String
    /// As stored by Safari; may be empty or just the URL for bookmarks that never got a name.
    let title: String
    let url: String?
    let children: [RawBookmark]
    var isFolder: Bool { url == nil }
}

/// Safari's bookmarks as parsed from Bookmarks.plist: the top-level folders, in display order.
struct SafariBookmarks: Sendable, Equatable {
    var roots: [RawBookmark] = []
    var favoritesID: String?
    var menuID: String?
    static let empty = SafariBookmarks()
    static let looseID = "hop.loose"
}

/// A folder that a service fills (the user's GitHub pull requests). The user can rename, move and delete the folder
/// like any other, but not what's in it.
struct LiveFolder: Sendable, Equatable {
    let id: String
    let title: String
    var items: [Bookmark] = []
}

enum BookmarkTree {
    /// Parent id of top-level folders (spaces).
    static let rootID = "hop.root"

    /// True for a bookmark title that is really no name at all (empty, or just its address).
    static func isUnnamed(_ title: String, url: String?) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url, !t.isEmpty else { return t.isEmpty }
        if t == url || t == url.displayHost { return true }
        func bare(_ s: String) -> String {
            var s = s.lowercased()
            for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
            if s.hasPrefix("www.") { s.removeFirst(4) }
            while s.hasSuffix("/") { s.removeLast() }
            return s
        }
        return bare(t) == bare(url)
    }

    /// A page title worth using as a bookmark name: trimmed, without an unread counter like "(3) ".
    static func cleanPageTitle(_ title: String) -> String? {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: #"^\(\d+\+?\)\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        guard !t.isEmpty, !placeholderTitles.contains(t.lowercased()), t.contains(" ") || URLInput.url(from: t) == nil else { return nil }
        return t
    }

    /// Titles Safari shows while a page loads or fails, or for its own pages (English and German).
    static let placeholderTitles: Set<String> = [
        "untitled", "loading…", "loading...", "failed to open page", "safari can’t open the page", "safari can't open the page",
        "start page", "favorites", "top sites", "new tab", "private browsing",
        "ohne titel", "laden …", "laden...", "fehler beim öffnen der seite", "safari kann die seite nicht öffnen",
        "startseite", "favoriten", "neuer tab", "privates surfen",
    ]

    private struct Info {
        var title: String
        var url: String?
        var isFolder: Bool
        var safariParent: String?
        var parent: String
        var rank: Int
        var created: Date?
        var isSafari: Bool { created == nil }
    }

    /// Merges Safari's bookmarks with Hop's edits into the tree the UI shows.
    static func build(safari: SafariBookmarks, edits: BookmarkEdits, learned: [String: String], defaultTop: Int = 4, live: LiveFolder? = nil) -> BookmarkLibrary {
        var info: [String: Info] = [:]
        var all: [String] = []

        func addSafari(_ n: RawBookmark, parent: String, index: Int) {
            guard info[n.id] == nil else { return }
            info[n.id] = Info(title: n.title, url: n.url, isFolder: n.isFolder, safariParent: parent, parent: parent, rank: index, created: nil)
            all.append(n.id)
            for (i, c) in n.children.enumerated() { addSafari(c, parent: n.id, index: i) }
        }
        for (i, r) in safari.roots.enumerated() { addSafari(r, parent: rootID, index: i) }
        for (id, node) in edits.created.sorted(by: { ($0.value.created, $0.key) < ($1.value.created, $1.key) }) where info[id] == nil {
            info[id] = Info(title: node.title, url: node.url, isFolder: node.url == nil, safariParent: nil, parent: "", rank: Int.max, created: node.created)
            all.append(id)
        }

        // Where each item lives: Hop's placement if it is still valid, otherwise Safari's.
        let fallbackFolder = safari.favoritesID.flatMap { info[$0] != nil ? $0 : nil }
            ?? safari.roots.first(where: \.isFolder)?.id
        // The live folder starts out in Favorites.
        if let live, let home = fallbackFolder {
            info[live.id] = Info(title: live.title, url: nil, isFolder: true, safariParent: home, parent: home, rank: 0, created: nil)
            all.append(live.id)
        }
        func acceptable(_ p: String, for id: String) -> Bool {
            if p == rootID { return info[id]?.isFolder == true && id != live?.id }
            return p != id && p != live?.id && info[p]?.isFolder == true
        }
        for id in all {
            var i = info[id]!
            if let p = edits.parents[id], acceptable(p, for: id) {
                i.parent = p
            } else if let sp = i.safariParent {
                i.parent = sp
            } else {
                i.parent = fallbackFolder ?? (i.isFolder ? rootID : "")
            }
            info[id] = i
        }
        // Break cycles (a folder moved into its own subtree) by sending the item back where it came from.
        for id in all {
            var seen: Set<String> = [id]
            var cur = info[id]!.parent
            while cur != rootID, let next = info[cur] {
                if !seen.insert(cur).inserted {
                    var i = info[id]!
                    i.parent = i.safariParent ?? fallbackFolder ?? rootID
                    info[id] = i
                    break
                }
                cur = next.parent
            }
        }

        var kids: [String: [String]] = [:]
        for id in all { kids[info[id]!.parent, default: []].append(id) }
        func sortedChildren(of folder: String) -> [String] {
            let list = kids[folder] ?? []
            let custom = edits.orders[folder] ?? []
            var pos: [String: Int] = [:]
            for (i, id) in custom.enumerated() where pos[id] == nil { pos[id] = i }
            // On top until the user moves it.
            if let live, pos[live.id] == nil { pos[live.id] = -1 }
            return list.sorted { a, b in
                let ia = info[a]!, ib = info[b]!
                let pa = pos[a] ?? Int.max, pb = pos[b] ?? Int.max
                if pa != pb { return pa < pb }
                if ia.isSafari != ib.isSafari { return ia.isSafari }
                if ia.rank != ib.rank { return ia.rank < ib.rank }
                if ia.created != ib.created { return (ia.created ?? .distantPast) < (ib.created ?? .distantPast) }
                return a < b
            }
        }

        func title(_ id: String, _ i: Info) -> String {
            if let t = edits.titles[id], !t.isEmpty { return t }
            if i.isFolder { return i.title.isEmpty ? "Untitled Folder" : i.title }
            let url = edits.urls[id] ?? i.url
            if !isUnnamed(i.title, url: url) { return i.title }
            return learned[id] ?? url?.displayHost ?? "Untitled"
        }

        var lib = BookmarkLibrary()
        lib.favoritesID = safari.favoritesID
        func node(_ id: String) -> Bookmark? {
            guard !edits.removed.contains(id), let i = info[id] else { return nil }
            if i.isFolder {
                let children = id == live?.id ? live!.items : sortedChildren(of: id).compactMap(node)
                return Bookmark(id: id, title: title(id, i), urlString: nil, children: children)
            }
            guard let url = edits.urls[id] ?? i.url, !url.isEmpty else { return nil }
            return Bookmark(id: id, title: title(id, i), urlString: url, children: [])
        }

        lib.roots = sortedChildren(of: rootID).compactMap(node).filter(\.isFolder)
        lib.favorites = lib.roots.first { $0.id == safari.favoritesID }
        lib.spaces = lib.roots.compactMap { folder in
            let isSafari = info[folder.id]?.isSafari ?? true
            if folder.id == safari.favoritesID { return makeSpace(folder, symbol: "star") }
            if isSafari && folder.children.isEmpty { return nil }
            if folder.id == safari.menuID { return makeSpace(folder, symbol: "book") }
            if folder.id == SafariBookmarks.looseID { return makeSpace(folder, symbol: "tray") }
            return makeSpace(folder, symbol: "folder")
        }
        for root in lib.roots { index(root, parent: nil, path: [], into: &lib) }
        lib.liveFolderID = live.flatMap { lib.byID[$0.id]?.id }

        // Tiles on top: the user's own list, else the first bookmarks in Favorites. Deleted ones drop out.
        let topIDs = edits.top ?? (lib.favorites?.children ?? []).lazy.filter { !$0.isFolder }.prefix(max(0, defaultTop)).map(\.id)
        var seenTop = Set<String>()
        lib.top = topIDs.compactMap { id in
            guard let b = lib.byID[id], !b.isFolder, seenTop.insert(id).inserted else { return nil }
            return b
        }
        lib.topIDs = seenTop

        lib.hopItems = Set(edits.created.keys)
        lib.editedItems = Set(edits.titles.keys).union(edits.urls.keys).union(edits.parents.keys.filter { info[$0]?.isSafari == true })
        lib.deleted = edits.removed.compactMap { id in
            guard let i = info[id] else { return nil }
            return Bookmark(id: id, title: title(id, i), urlString: i.isFolder ? nil : (edits.urls[id] ?? i.url), children: [])
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return lib
    }

    static func makeSpace(_ folder: Bookmark, symbol: String) -> Space {
        let (emoji, title) = splitEmoji(folder.title)
        return Space(id: folder.id, title: title, emoji: emoji, symbol: symbol, folder: folder)
    }

    /// "⚡️ Daily use" → ("⚡️", "Daily use"). Lets users give a space an icon right from Safari.
    static func splitEmoji(_ title: String) -> (String?, String) {
        guard let first = title.first,
              first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) })
        else { return (nil, title) }
        let rest = title.dropFirst().trimmingCharacters(in: .whitespaces)
        return (String(first), rest.isEmpty ? title : rest)
    }

    private static func index(_ node: Bookmark, parent: String?, path: [String], into lib: inout BookmarkLibrary) {
        lib.byID[node.id] = node
        if let parent { lib.parentOf[node.id] = parent }
        lib.pathOf[node.id] = path.joined(separator: " › ")
        if let key = node.key {
            lib.links.append(node)
            if lib.exact[key.full] == nil { lib.exact[key.full] = node.id }
        }
        let childPath = path + [parent == nil ? splitEmoji(node.title).1 : node.title]
        for child in node.children {
            index(child, parent: node.id, path: childPath, into: &lib)
        }
    }
}
