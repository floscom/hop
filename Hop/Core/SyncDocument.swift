import Foundation

/// What Hop shares through iCloud Drive: every setting and bookmark edit as its own entry with the time it
/// changed. Merging takes the newer entry for each one, so Macs never overwrite each other's other changes,
/// and a Mac whose write got lost just writes its newer entries again.
struct SyncDocument: Codable, Equatable {
    struct Entry: Codable, Equatable {
        /// `nil` means removed.
        var v: String?
        var t: Double
    }

    static let currentVersion = 1
    var version = currentVersion
    var entries: [String: Entry] = [:]
    /// Safari item ID in the entries → its name and place, to find it on a Mac where Safari gave it another ID.
    var about: [String: String]?
    /// Such an ID → this Mac's ID. Kept in this Mac's copy only.
    var aliases: [String: String]?

    var state: [String: String] { entries.compactMapValues(\.v) }

    /// Notes what changed on this Mac since the last call.
    mutating func record(_ state: [String: String], at time: Double) {
        for (key, value) in state where entries[key]?.v != value { entries[key] = Entry(v: value, t: time) }
        for (key, entry) in entries where entry.v != nil && state[key] == nil { entries[key] = Entry(v: nil, t: time) }
    }

    /// Takes over what's newer in `cloud`. On a tie the cloud wins: a Mac that joins stamps everything with 0,
    /// so it adopts the shared settings and only adds what the cloud doesn't have.
    mutating func merge(_ cloud: SyncDocument) {
        for (key, theirs) in cloud.entries where theirs.t >= entries[key]?.t ?? -.infinity { entries[key] = theirs }
        if let theirs = cloud.about { about = theirs.merging(about ?? [:]) { _, mine in mine } }
    }
}

/// `BookmarkEdits` as flat entries. Safari may give the same folder or bookmark a different ID on each Mac:
/// Favorites and Bookmarks Menu travel under fixed names, everything else is matched by name and place.
struct SyncIDs {
    var favorites: String?
    var menu: String?
    /// This Mac's Safari items: ID → name and place (see `prints`).
    var known: [String: String] = [:]
    /// ID used in the shared entries → this Mac's ID for the same item.
    var aliases: [String: String] = [:]

    func shared(_ id: String) -> String {
        if id == favorites { return "@favorites" }
        if id == menu { return "@menu" }
        return aliases.filter { $0.value == id }.keys.min() ?? id
    }

    func local(_ id: String) -> String {
        if id == "@favorites" { return favorites ?? id }
        if id == "@menu" { return menu ?? id }
        return aliases[id] ?? id
    }

    /// Folders by their path of names, bookmarks by address and folder.
    static func prints(_ roots: [RawBookmark], favorites: String?, menu: String?) -> [String: String] {
        var out: [String: String] = [:]
        func walk(_ node: RawBookmark, in path: String) {
            let name = node.id == favorites ? "@favorites" : node.id == menu ? "@menu" : node.title
            let own = path + "/" + name
            out[node.id] = node.url.map { "link " + $0 + " in " + path } ?? "folder " + own
            for child in node.children { walk(child, in: own) }
        }
        for root in roots { walk(root, in: "") }
        return out
    }

    /// Finds this Mac's items behind IDs it doesn't know.
    mutating func match(_ about: [String: String]) {
        var free: [String: [String]] = [:]
        let taken = Set(aliases.values)
        for (id, print) in known where about[id] == nil && !taken.contains(id) { free[print, default: []].append(id) }
        free = free.mapValues { $0.sorted() }
        for (id, print) in about.sorted(by: { $0.key < $1.key }) where known[id] == nil && aliases[id] == nil {
            if free[print]?.isEmpty == false { aliases[id] = free[print]!.removeFirst() }
        }
    }

    /// What to tell other Macs about the Safari items that `state` mentions.
    func about(_ state: [String: String]) -> [String: String] {
        var mentioned = Set<String>()
        for (key, value) in state {
            if let slash = key.firstIndex(of: "/") { mentioned.insert(String(key[key.index(after: slash)...])) }
            if key.hasPrefix("parent/") { mentioned.insert(value) }
            if key.hasPrefix("order/") || key == "top" { mentioned.formUnion(Self.decode([String].self, value) ?? []) }
        }
        return Dictionary(uniqueKeysWithValues: mentioned.compactMap { id in known[id].map { (id, $0) } })
    }

    func entries(for e: BookmarkEdits) -> [String: String] {
        var out: [String: String] = [:]
        for (id, node) in e.created { out["created/" + shared(id)] = Self.json(node) }
        for (id, title) in e.titles { out["title/" + shared(id)] = title }
        for (id, url) in e.urls { out["url/" + shared(id)] = url }
        for (id, parent) in e.parents { out["parent/" + shared(id)] = shared(parent) }
        for (id, order) in e.orders { out["order/" + shared(id)] = Self.json(order.map(shared)) }
        for id in e.removed { out["removed/" + shared(id)] = "1" }
        if let top = e.top { out["top"] = Self.json(top.map(shared)) }
        return out
    }

    func edits(from entries: [String: String]) -> BookmarkEdits {
        var e = BookmarkEdits()
        for (key, value) in entries {
            if key == "top" { e.top = Self.decode([String].self, value)?.map(local); continue }
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let id = local(parts[1])
            switch parts[0] {
            case "created": e.created[id] = Self.decode(BookmarkEdits.Node.self, value)
            case "title": e.titles[id] = value
            case "url": e.urls[id] = value
            case "parent": e.parents[id] = local(value)
            case "order": e.orders[id] = Self.decode([String].self, value)?.map(local)
            case "removed": e.removed.insert(id)
            default: break
            }
        }
        return e
    }

    static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func decode<T: Decodable>(_ type: T.Type, _ string: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(string.utf8))
    }
}
