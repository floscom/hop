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
    }
}

/// `BookmarkEdits` as flat entries. Safari may give its Favorites and Bookmarks Menu folders a different ID on
/// each Mac, so those travel under fixed names.
struct SyncIDs {
    var favorites: String?
    var menu: String?

    func shared(_ id: String) -> String { id == favorites ? "@favorites" : id == menu ? "@menu" : id }
    func local(_ id: String) -> String { id == "@favorites" ? favorites ?? id : id == "@menu" ? menu ?? id : id }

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
