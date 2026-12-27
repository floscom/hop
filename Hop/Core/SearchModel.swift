import AppKit
import Observation

enum SearchItem: Identifiable, Equatable {
    case tab(TrackedTab)
    case bookmark(Bookmark, path: String)
    case folder(Bookmark, path: String)
    case repository(Repository)
    case openURL(URL)
    case webSearch(String, SearchEngine)
    case suggestion(String, SearchEngine)
    case history(HistoryPage)
    case newTab

    var id: String {
        switch self {
        case .tab(let t): "t\(t.uid)"
        case .bookmark(let b, _): "b\(b.id)"
        case .folder(let b, _): "f\(b.id)"
        case .repository(let r): "r\(r.fullName)"
        case .openURL(let u): "u\(u.absoluteString)"
        case .webSearch(let q, _): "s\(q)"
        case .suggestion(let s, _): "g\(s)"
        case .history(let p): "h\(p.key)"
        case .newTab: "new"
        }
    }

    var section: String {
        switch self {
        case .tab: "Open Tabs"
        case .bookmark, .folder: "Bookmarks"
        case .repository: "Repositories"
        case .suggestion: "Google Suggestions"
        case .history: "History"
        case .openURL, .webSearch, .newTab: ""
        }
    }
}

/// Spotlight-style search over open tabs, bookmarks, GitHub repositories and history, with folder browsing and web search suggestions.
@MainActor
@Observable
final class SearchModel {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            // Other results now, so back to the best one.
            selection = 0
            recompute()
        }
    }
    private(set) var results: [SearchItem] = []
    /// Where the bookmarks that didn't fit above history and suggestions continue.
    private var moreBookmarksStart = Int.max
    var selection = 0
    /// Folder being browsed (nil = everything).
    private(set) var scope: [Bookmark] = []
    /// When set, Enter on a URL/search navigates this tab instead of opening a new one.
    private(set) var editingTab: TrackedTab?

    @ObservationIgnored private let safari: SafariController
    @ObservationIgnored private let store: BookmarkStore
    @ObservationIgnored private let repos: Repositories
    @ObservationIgnored let history = SafariHistory()
    @ObservationIgnored let suggestions = SearchSuggestions()
    @ObservationIgnored private let prefs = Preferences.shared
    @ObservationIgnored private var pointer = NSPoint.zero
    @ObservationIgnored private var index: [(item: Bookmark, path: String, title: String, url: String)] = []
    @ObservationIgnored private var indexGeneration = -1
    @ObservationIgnored var onClose: (() -> Void)?

    init(safari: SafariController, store: BookmarkStore, repos: Repositories) {
        self.safari = safari
        self.store = store
        self.repos = repos
        repos.onChange = { [weak self] in self?.lateUpdate() }
        history.onChange = { [weak self] in self?.lateUpdate() }
        suggestions.onChange = { [weak self] in self?.lateUpdate() }
    }

    /// Picks up new pages from Safari's history and new repositories from GitHub.
    func refreshSources() {
        repos.refresh()
        if prefs.showHistory { history.refresh() } else { history.clear() }
    }

    func reset(editing tab: TrackedTab? = nil) {
        scope = []
        editingTab = tab
        selection = 0
        let q = tab?.url ?? ""
        if query == q { recompute() } else { query = q }
    }

    func enter(_ folder: Bookmark) {
        scope.append(folder)
        selection = 0
        if query.isEmpty { recompute() } else { query = "" }
    }

    /// Backspace on an empty field goes up one folder.
    func leaveFolder() -> Bool {
        guard !scope.isEmpty else { return false }
        scope.removeLast()
        selection = 0
        recompute()
        return true
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        pointer = NSEvent.mouseLocation
        selection = (selection + delta + results.count) % results.count
    }

    /// Selects the row under the pointer, but only if the pointer moved there: a row that appears under
    /// a resting pointer must not change what ↩ opens.
    func hover(_ index: Int) {
        if NSEvent.mouseLocation != pointer { selection = index }
    }

    /// ⇥ browses into the selected folder, or completes the query with the selected suggestion.
    /// Returns the new text for the field in that case.
    func tab() -> String? {
        guard results.indices.contains(selection) else { return nil }
        switch results[selection] {
        case .folder(let folder, _): enter(folder); return nil
        case .suggestion(let text, _): query = text; return text
        default: return nil
        }
    }

    func section(at index: Int) -> String {
        index >= moreBookmarksStart ? "More Bookmarks" : results[index].section
    }

    // MARK: Results

    private func rebuildIndexIfNeeded() {
        guard store.generation != indexGeneration else { return }
        indexGeneration = store.generation
        let lib = store.library
        index = lib.byID.values.map { b in
            (b, lib.pathOf[b.id] ?? "", b.title.lowercased(), (b.urlString ?? "").lowercased())
        }
    }

    /// History, repositories or suggestions arrived after the other results: show them, and keep the same item selected.
    private func lateUpdate() {
        let selected = results.indices.contains(selection) ? results[selection].id : nil
        recompute()
        if let i = results.firstIndex(where: { $0.id == selected }), i != selection { selection = i }
    }

    /// Addresses and folder searches aren't sent to Google.
    private func suggestionQuery(_ q: String) -> String? {
        prefs.showSuggestions && scope.isEmpty && q.count >= 2 && !q.contains("://") && URLInput.url(from: q) == nil ? q : nil
    }

    func recompute() {
        rebuildIndexIfNeeded()
        let q = query.trimmingCharacters(in: .whitespaces)
        var items: [SearchItem] = []
        var moreStart = Int.max
        let lib = store.library
        suggestions.update(for: suggestionQuery(q))

        if let folder = scope.last {
            let path = (lib.pathOf[folder.id].map { $0.isEmpty ? "" : $0 + " › " } ?? "") + folder.title
            let kids = folder.children.map { $0.isFolder ? SearchItem.folder($0, path: path) : .bookmark($0, path: path) }
            items = q.isEmpty ? kids : kids.filter { item in
                switch item {
                case .bookmark(let b, _), .folder(let b, _): Self.score(q, title: b.title.lowercased(), url: (b.urlString ?? "").lowercased()) != nil
                default: false
                }
            }
        } else if q.isEmpty || (editingTab != nil && q == editingTab?.url) {
            if editingTab == nil { items.append(.newTab) }
            let tabs = safari.windows.flatMap(\.tabs)
            items += tabs.prefix(30).map { .tab($0) }
            let favs: [SearchItem] = (lib.favorites?.children ?? []).prefix(30).map { $0.isFolder ? .folder($0, path: "Favorites") : .bookmark($0, path: "Favorites") }
            if prefs.showHistory { items += history.recent(4, except: Self.keys(of: items + favs)).map { .history($0) } }
            items += favs
        } else {
            let lower = q.lowercased()
            if let url = URLInput.url(from: q) { items.append(.openURL(url)) }

            var tabHits: [(SearchItem, Int)] = []
            for t in safari.windows.flatMap(\.tabs) {
                if let s = Self.score(lower, title: t.displayTitle.lowercased(), url: t.url.lowercased()) { tabHits.append((.tab(t), s + 15)) }
            }
            var bmHits: [(SearchItem, Int)] = []
            for e in index {
                guard let s = Self.score(lower, title: e.title, url: e.url) else { continue }
                bmHits.append((e.item.isFolder ? .folder(e.item, path: e.path) : .bookmark(e.item, path: e.path), s))
            }
            tabHits.sort { $0.1 > $1.1 }
            bmHits.sort { $0.1 > $1.1 }
            let topTabs = tabHits.prefix(6).map(\.0)
            let bookmarks = bmHits.prefix(24).map(\.0)
            let repoHits = repos.matches(lower, limit: 5, except: Self.keys(of: topTabs + bookmarks))
            let topRepos = repoHits.map { SearchItem.repository($0.repo) }
            // The section holding the best match comes first (like Spotlight's top hit).
            let sections = [(topTabs, tabHits.first?.1), (Array(bookmarks.prefix(4)), bmHits.first?.1), (topRepos, repoHits.first?.score)]
            items += sections.enumerated()
                .sorted { ($0.element.1 ?? .min, $1.offset) > ($1.element.1 ?? .min, $0.offset) }
                .flatMap(\.element.0)

            // When no tab, bookmark, repository or address fits, ↩ searches the web rather than opening an old page.
            let web = SearchItem.webSearch(q, prefs.searchEngine)
            let webFirst = items.isEmpty
            if webFirst { items.append(web) }
            if prefs.showHistory {
                items += history.matches(q, limit: webFirst ? 3 : 2, except: Self.keys(of: topTabs + bookmarks + topRepos)).map { .history($0) }
            }
            if !webFirst { items.append(web) }
            items += suggestions.items.filter { $0.lowercased() != lower }.prefix(5).map { .suggestion($0, prefs.searchEngine) }
            if bookmarks.count > 4 {
                moreStart = items.count
                items += bookmarks.dropFirst(4)
            }
        }

        pointer = NSEvent.mouseLocation
        moreBookmarksStart = moreStart
        results = items
        selection = min(selection, max(0, items.count - 1))
    }

    /// Pages already in the list as a tab, bookmark or repository (`URLKey.full`).
    private static func keys(of items: [SearchItem]) -> Set<String> {
        Set(items.compactMap { item in
            switch item {
            case .tab(let t): URLKey(t.url)?.full
            case .bookmark(let b, _): b.key?.full
            case .repository(let r): r.key
            default: nil
            }
        })
    }

    /// Simple, fast relevance: every word must appear in the title or URL; prefixes score higher.
    /// `loose` also takes words whose letters are only in the title in the same order.
    static func score(_ query: String, title: String, url: String, loose: Bool = true) -> Int? {
        var total = 0
        for word in query.split(separator: " ") {
            let w = String(word)
            if title.hasPrefix(w) { total += 100 }
            else if title.contains(" " + w) || title.contains("-" + w) || title.contains("/" + w) { total += 70 }
            else if title.contains(w) { total += 50 }
            else if url.contains("://" + w) || url.contains("://www." + w) || url.contains("." + w) { total += 45 }
            else if url.contains(w) { total += 25 }
            else if loose, fuzzy(w, in: title) { total += 10 }
            else { return nil }
        }
        return total - min(title.count, 60) / 6
    }

    private static func fuzzy(_ needle: String, in hay: String) -> Bool {
        guard needle.count >= 3 else { return false }
        var it = hay.makeIterator()
        outer: for c in needle {
            while let h = it.next() { if h == c { continue outer } }
            return false
        }
        return true
    }

    // MARK: Activation

    /// Runs the selected item. `alternate` (⌘↩) forces a new tab.
    func activate(_ item: SearchItem? = nil, alternate: Bool = false) {
        guard let item = item ?? (results.indices.contains(selection) ? results[selection] : nil) else {
            if let url = URLInput.url(from: query) { open(url) }
            return
        }
        switch item {
        case .folder(let b, _):
            enter(b)
            return
        case .tab(let t):
            safari.activateTab(t)
        case .bookmark(let b, _):
            safari.open(b, newTab: alternate)
        case .openURL(let url):
            open(url, alternate: alternate)
        case .history(let page):
            if let url = URL(string: page.url) { open(url, alternate: alternate) }
        case .repository(let repo):
            if let url = URL(string: repo.url) { open(url, alternate: alternate) }
        case .webSearch(let q, let engine), .suggestion(let q, let engine):
            if let url = engine.url(for: q) { open(url, alternate: alternate) }
        case .newTab:
            safari.newTab()
        }
        onClose?()
    }

    private func open(_ url: URL, alternate: Bool = false) {
        if editingTab != nil && !alternate { safari.navigateCurrentTab(to: url) } else { safari.openURL(url) }
    }
}
