import Foundation

struct TrackedTab: Identifiable, Equatable, Sendable {
    let uid: Int
    let windowID: Int
    var index: Int
    var url: String
    var title: String
    /// Bookmark id this tab belongs to (Arc-style "pinned" tab), if any.
    var owner: String?

    var id: Int { uid }
    var displayTitle: String {
        if !title.isEmpty { return title }
        if url.isEmpty || url.hasPrefix("favorites:") || url == "about:blank" { return "New Tab" }
        return url.displayHost
    }
}

struct TrackedWindow: Identifiable, Equatable, Sendable {
    let id: Int
    var tabs: [TrackedTab]
    var current: Int

    var currentTab: TrackedTab? { tabs.indices.contains(current - 1) ? tabs[current - 1] : nil }
}

/// Safari's Apple Event interface has no stable tab ids, so we keep our own:
/// each poll is aligned with the previous one (LCS on URLs) to carry tab identity and
/// bookmark ownership forward, even when a tab navigates somewhere else.
struct TabTracker {
    private(set) var windows: [TrackedWindow] = []
    private var nextUID = 1
    private var pending: [(windowID: Int, index: Int, owner: String, deadline: Date)] = []
    private var restored = false

    mutating func expectOwner(_ owner: String, windowID: Int, index: Int) {
        pending.append((windowID, index, owner, Date().addingTimeInterval(6)))
    }

    mutating func setOwner(_ owner: String?, uid: Int) {
        for w in windows.indices {
            if let t = windows[w].tabs.firstIndex(where: { $0.uid == uid }) { windows[w].tabs[t].owner = owner }
        }
    }

    mutating func update(_ raw: [RawWindow], exact: [String: String], saved: [String: String]) -> [TrackedWindow] {
        let previous = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let now = Date()
        pending.removeAll { $0.deadline < now }

        var out: [TrackedWindow] = []
        for rw in raw {
            let prev = previous[rw.id]?.tabs ?? []
            let map = Self.align(prev.map(\.url), rw.urls)
            var tabs: [TrackedTab] = []
            tabs.reserveCapacity(rw.urls.count)
            for (i, url) in rw.urls.enumerated() {
                let title = rw.titles.indices.contains(i) ? rw.titles[i] : ""
                if let oi = map[i] {
                    var t = prev[oi]
                    t.index = i + 1; t.url = url; t.title = title
                    tabs.append(t)
                } else {
                    tabs.append(TrackedTab(uid: nextUID, windowID: rw.id, index: i + 1, url: url, title: title, owner: nil))
                    nextUID += 1
                }
            }

            // Tabs Hop just opened for a bookmark.
            pending.removeAll { p in
                guard p.windowID == rw.id, tabs.indices.contains(p.index - 1) else { return false }
                tabs[p.index - 1].owner = p.owner
                return true
            }

            for i in tabs.indices where tabs[i].owner == nil {
                // Ownership remembered from the previous run of Hop.
                if !restored, let owner = saved["\(rw.id)|\(tabs[i].url)"] {
                    tabs[i].owner = owner
                } else if map[i] == nil || prev[map[i]!].url != tabs[i].url, let key = URLKey(tabs[i].url), let owner = exact[key.full] {
                    // A tab showing exactly a bookmark's URL belongs to that bookmark.
                    tabs[i].owner = owner
                }
            }
            out.append(TrackedWindow(id: rw.id, tabs: tabs, current: rw.current))
        }
        restored = true
        windows = out
        return out
    }

    /// Ownership worth remembering across launches ("windowID|url" → bookmark id).
    var ownershipSnapshot: [String: String] {
        var d: [String: String] = [:]
        for w in windows { for t in w.tabs { if let o = t.owner { d["\(w.id)|\(t.url)"] = o } } }
        return d
    }

    /// For each element of `b`, the index of the same tab in `a` (or nil if it is new).
    static func align(_ a: [String], _ b: [String]) -> [Int?] {
        let n = a.count, m = b.count
        var result = [Int?](repeating: nil, count: m)
        guard n > 0, m > 0 else { return result }
        if a == b { return (0..<m).map { $0 } }
        guard n * m <= 250_000 else {
            for i in 0..<min(n, m) { result[i] = i }
            return result
        }

        // Longest common subsequence on URLs: unchanged tabs.
        let w = m + 1
        var dp = [Int32](repeating: 0, count: (n + 1) * w)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i * w + j] = a[i] == b[j] ? dp[(i + 1) * w + j + 1] + 1 : max(dp[(i + 1) * w + j], dp[i * w + j + 1])
            }
        }
        var anchors: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { anchors.append((i, j)); i += 1; j += 1 }
            else if dp[(i + 1) * w + j] >= dp[i * w + j + 1] { i += 1 }
            else { j += 1 }
        }
        anchors.append((n, m))

        // Equal-sized gaps between anchors are tabs that navigated.
        var usedA = Set<Int>()
        var pi = 0, pj = 0
        for (ai, bj) in anchors {
            if ai - pi == bj - pj {
                for k in 0..<(ai - pi) { result[pj + k] = pi + k; usedA.insert(pi + k) }
            }
            if ai < n { result[bj] = ai; usedA.insert(ai) }
            pi = ai + 1; pj = bj + 1
        }

        // Leftovers with identical URLs: moved tabs.
        for j in 0..<m where result[j] == nil {
            if let i = (0..<n).first(where: { !usedA.contains($0) && a[$0] == b[j] }) {
                result[j] = i; usedA.insert(i)
            }
        }
        return result
    }
}
