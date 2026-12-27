import AppKit
import Observation

/// Live view of Safari's windows and tabs, plus every action Hop can perform in Safari.
@MainActor
@Observable
final class SafariController {
    enum Status: Equatable { case notRunning, askingPermission, denied, ok }

    private(set) var status: Status = .notRunning
    private(set) var windows: [TrackedWindow] = []
    private(set) var currentTab: TrackedTab?
    /// Bookmark id → open tabs belonging to it.
    private(set) var ownedTabs: [String: [TrackedTab]] = [:]
    /// Optimistic highlight right after a click, until Safari confirms.
    private(set) var pendingBookmark: String?
    private(set) var pendingTab: Int?

    @ObservationIgnored let bridge = SafariBridge()
    @ObservationIgnored private var tracker = TabTracker()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var lastRawCount = -1
    @ObservationIgnored private var again = false
    @ObservationIgnored private var safariFrontmost = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var library: () -> BookmarkLibrary = { .empty }
    @ObservationIgnored private var landing: [String: String]
    @ObservationIgnored private var savedOwners: [String: String]
    @ObservationIgnored var isVisible = true { didSet { if isVisible != oldValue { reschedule(); if isVisible { refresh() } } } }
    /// Called with ids of Safari windows that just appeared.
    @ObservationIgnored var onNewWindows: (([Int]) -> Void)?
    /// Called with (page title, bookmark id) for tabs showing their bookmark's page, so unnamed bookmarks get a name.
    @ObservationIgnored var learnTitle: ((String, String) -> Void)?

    init() {
        landing = UserDefaults.standard.dictionary(forKey: "landingPrefixes") as? [String: String] ?? [:]
        savedOwners = UserDefaults.standard.dictionary(forKey: "tabOwners") as? [String: String] ?? [:]
    }

    var isRunning: Bool { status != .notRunning }

    func start(library: @escaping () -> BookmarkLibrary) {
        self.library = library
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == SafariBridge.bundleID else { return }
            MainActor.assumeIsolated { self?.connect() }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == SafariBridge.bundleID else { return }
            MainActor.assumeIsolated { self?.disconnected() }
        })
        safariFrontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SafariBridge.bundleID
        connect()
    }

    func frontmostChanged(isSafari: Bool) {
        guard isSafari != safariFrontmost else { return }
        safariFrontmost = isSafari
        reschedule()
        if isSafari { refresh() }
    }

    // MARK: Connection & polling

    private func connect() {
        guard bridge.isRunning else { disconnected(); return }
        if status == .notRunning || status == .denied { status = .askingPermission }
        let bridge = bridge
        bridge.queue.async {
            let result = bridge.permission(ask: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    log.info("Safari automation permission: \(result)")
                    switch Int(result) {
                    case 0: self.status = .ok; self.refresh()
                    case AEError.notRunning: self.status = .notRunning
                    default: self.status = .denied
                    }
                    self.reschedule()
                }
            }
        }
    }

    private func disconnected() {
        status = .notRunning
        windows = []; currentTab = nil; ownedTabs = [:]
        tracker = TabTracker()
        reschedule()
    }

    /// Polls only while it matters: fast while Safari is frontmost, slow otherwise, never while hidden.
    private func reschedule() {
        timer?.invalidate(); timer = nil
        let interval: TimeInterval
        switch status {
        case .ok: interval = safariFrontmost ? 0.8 : 2.5
        case .denied: interval = 3 // waiting for the user to allow automation
        default: return
        }
        guard isVisible || status == .denied else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.status == .denied { self.recheckPermission() } else { self.refresh() }
            }
        }
        t.tolerance = interval * 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func recheckPermission() {
        let bridge = bridge
        bridge.queue.async {
            let ok = bridge.permission(ask: false) == 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    if ok { self?.status = .ok; self?.reschedule(); self?.refresh() }
                }
            }
        }
    }

    func refresh() {
        guard status == .ok else { return }
        if inFlight { again = true; return }
        inFlight = true
        let bridge = bridge
        bridge.queue.async {
            let result = Result { try bridge.snapshot() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in self?.apply(result) }
            }
        }
    }

    private func apply(_ result: Result<[RawWindow], Error>) {
        inFlight = false
        switch result {
        case .success(let raw):
            if raw.count != lastRawCount {
                lastRawCount = raw.count
                log.info("Safari snapshot: \(raw.count) browser windows, \(raw.reduce(0) { $0 + $1.urls.count }) tabs")
            }
            let before = Set(windows.map(\.id))
            let lib = library()
            let updated = tracker.update(raw, exact: lib.exact, saved: savedOwners)
            if updated != windows {
                if updated.map(\.tabs.count) != windows.map(\.tabs.count) {
                    log.info("Safari: \(updated.count) windows, \(updated.reduce(0) { $0 + $1.tabs.count }) tabs")
                }
                windows = updated; recompute()
                learnTitles(lib)
            }
            if pendingBookmark != nil || pendingTab != nil { pendingBookmark = nil; pendingTab = nil }
            let owners = tracker.ownershipSnapshot
            if owners != savedOwners {
                savedOwners = owners
                UserDefaults.standard.set(owners, forKey: "tabOwners")
            }
            let fresh = updated.map(\.id).filter { !before.contains($0) }
            if !fresh.isEmpty { onNewWindows?(fresh) }
        case .failure(let error as AEError) where error.code == AEError.notPermitted:
            log.error("Safari snapshot not permitted")
            status = .denied; reschedule()
        case .failure(let error as AEError) where error.code == AEError.notRunning:
            disconnected()
        case .failure(let error):
            log.error("Safari snapshot failed: \(String(describing: error))")
        }
        if again { again = false; refresh() }
    }

    /// A tab showing its bookmark's own page carries a good name for it. Only a title seen twice in a row
    /// (so not one from mid-load) on the bookmark's exact address, or where it redirects to, is used.
    private func learnTitles(_ lib: BookmarkLibrary) {
        guard let learn = learnTitle else { return }
        var seen: [String: String] = [:]
        for w in windows {
            for t in w.tabs {
                guard let owner = t.owner, BookmarkTree.cleanPageTitle(t.title) != nil,
                      let b = lib.byID[owner], let bk = b.key, let tk = URLKey(t.url) else { continue }
                let landingKey = landing[owner].flatMap(URLKey.init(stored:))
                let redirected = landingKey.map { lk in lk.contains(tk) && tk.path.split(separator: "/").count <= lk.path.split(separator: "/").count + 1 } ?? false
                guard tk.full == bk.full || redirected else { continue }
                seen[owner] = t.title
                if titleCandidates[owner] == t.title { learn(t.title, owner) }
            }
        }
        titleCandidates = seen
    }

    @ObservationIgnored private var titleCandidates: [String: String] = [:]

    private func recompute() {
        var owned: [String: [TrackedTab]] = [:]
        for w in windows { for t in w.tabs { if let o = t.owner { owned[o, default: []].append(t) } } }
        ownedTabs = owned
        currentTab = windows.first?.currentTab
    }

    #if DEBUG
    func injectForSnapshot(_ raw: [RawWindow], library: @escaping () -> BookmarkLibrary) {
        self.library = library
        status = .ok
        windows = tracker.update(raw, exact: library().exact, saved: [:])
        recompute()
        learnTitles(library())
        learnTitles(library())
    }
    #endif

    // MARK: Queries used by the UI

    var frontWindow: TrackedWindow? { windows.first }

    func isCurrent(bookmark id: String) -> Bool {
        if let p = pendingBookmark { return p == id }
        return currentTab?.owner == id && pendingTab == nil
    }

    func isCurrent(tab: TrackedTab) -> Bool {
        if let p = pendingTab { return p == tab.uid }
        return pendingBookmark == nil && currentTab?.uid == tab.uid
    }

    func isOpen(bookmark id: String) -> Bool { ownedTabs[id]?.isEmpty == false }

    /// Tabs that don't belong to a bookmark, per window, front window first.
    var looseTabs: [(window: TrackedWindow, tabs: [TrackedTab])] {
        let lib = library()
        return windows.map { w in (w, w.tabs.filter { $0.owner == nil || lib.byID[$0.owner!] == nil }) }
    }

    // MARK: Actions

    /// Arc-style: switch to the bookmark's tab if it is open, otherwise open it in a new tab.
    func open(_ bookmark: Bookmark, newTab: Bool = false) {
        guard let url = bookmark.urlString else { return }
        if !newTab, let tab = bestTab(for: bookmark) {
            if tab.owner != bookmark.id { tracker.setOwner(bookmark.id, uid: tab.uid); windows = tracker.windows; recompute() }
            pendingBookmark = bookmark.id
            activateTab(tab)
            return
        }
        pendingBookmark = bookmark.id
        guard status == .ok else { launchSafari(with: url); return }
        let bridge = bridge, front = frontWindow?.id, id = bookmark.id
        bridge.queue.async {
            let made = try? bridge.openTab(url: url, windowID: front)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    if let made { self.tracker.expectOwner(id, windowID: made.windowID, index: made.index) }
                    self.refresh()
                    self.learnLanding(for: bookmark)
                }
            }
        }
    }

    func activateTab(_ tab: TrackedTab) {
        if pendingBookmark == nil { pendingTab = tab.uid }
        let bridge = bridge
        bridge.queue.async {
            try? bridge.activate(windowID: tab.windowID, index: tab.index, expectedURL: tab.url)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
        }
    }

    func close(_ tabs: [TrackedTab]) {
        let groups = Dictionary(grouping: tabs, by: \.windowID)
        let bridge = bridge
        bridge.queue.async {
            for (wid, ts) in groups { try? bridge.close(windowID: wid, tabs: ts.map { ($0.index, $0.url) }) }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
        }
    }

    func closeTabs(of bookmark: Bookmark) { close(ownedTabs[bookmark.id] ?? []) }

    /// Makes `tab` the bookmark's own tab (e.g. after the tab was dragged into the bookmarks).
    func assignOwner(_ bookmarkID: String, to tab: TrackedTab) {
        tracker.setOwner(bookmarkID, uid: tab.uid)
        windows = tracker.windows
        recompute()
    }

    /// Like Arc's "Clear": closes the front window's tabs that don't belong to a bookmark.
    func clearLooseTabs() {
        guard let front = looseTabs.first else { return }
        close(front.tabs)
    }

    /// Sends the bookmark's tab back to the bookmarked URL.
    func reset(_ bookmark: Bookmark) {
        guard let url = bookmark.urlString, let tab = ownedTabs[bookmark.id]?.first else { return }
        let bridge = bridge
        bridge.queue.async {
            try? bridge.navigate(windowID: tab.windowID, index: tab.index, url: url)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
        }
    }

    func openURL(_ url: URL, newWindow: Bool = false) {
        guard status == .ok else { launchSafari(with: url.absoluteString); return }
        let bridge = bridge, front = frontWindow?.id
        bridge.queue.async {
            if newWindow { try? bridge.openWindow(url: url.absoluteString) } else { _ = try? bridge.openTab(url: url.absoluteString, windowID: front) }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
        }
    }

    func navigateCurrentTab(to url: URL) {
        guard status == .ok, let tab = currentTab else { openURL(url); return }
        let bridge = bridge
        bridge.queue.async {
            try? bridge.navigate(windowID: tab.windowID, index: tab.index, url: url.absoluteString)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
        }
    }

    func newTab() {
        guard status == .ok else { launchSafari(with: nil); return }
        let bridge = bridge, front = frontWindow?.id
        bridge.queue.async {
            _ = try? bridge.openTab(url: nil, windowID: front)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
        }
    }

    func bringSafariToFront() {
        let bridge = bridge
        bridge.queue.async { bridge.activateApp() }
    }

    private func launchSafari(with url: String?) {
        guard let appURL = SafariBridge.appURL else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let url, let u = URL(string: url) {
            NSWorkspace.shared.open([u], withApplicationAt: appURL, configuration: config)
        } else {
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
    }

    // MARK: Bookmark ↔ tab matching

    private func bestTab(for bookmark: Bookmark) -> TrackedTab? {
        let frontID = frontWindow?.id
        func pick(_ tabs: [TrackedTab]) -> TrackedTab? {
            tabs.first { $0.uid == currentTab?.uid } ?? tabs.first { $0.windowID == frontID } ?? tabs.first
        }
        if let owned = ownedTabs[bookmark.id], let t = pick(owned) { return t }

        // Adopt a loose tab that is clearly this bookmark's site, instead of opening a duplicate.
        guard let key = bookmark.key else { return nil }
        let landingKey = landing[bookmark.id].flatMap(URLKey.init(stored:))
        let lib = library()
        let loose = windows.flatMap(\.tabs).filter { $0.owner == nil || lib.byID[$0.owner!] == nil }
        let candidates = loose.filter { tab in
            guard let tk = URLKey(tab.url) else { return false }
            if tk.full == key.full { return true }
            if !key.path.isEmpty, key.contains(tk) { return true }
            if let landingKey, !landingKey.path.isEmpty, landingKey.contains(tk) { return true }
            return false
        }
        return pick(candidates)
    }

    /// After opening a bookmark, remember where it ended up (gmail.com → mail.google.com/mail),
    /// so tabs opened elsewhere for the same site can be matched later.
    private func learnLanding(for bookmark: Bookmark) {
        // A pull request that redirects ended up on a sign-in page, which says nothing about it.
        guard let key = bookmark.key, !library().isLiveItem(bookmark.id) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let tab = self.ownedTabs[bookmark.id]?.first, let tk = URLKey(tab.url) else { return }
                guard !key.contains(tk) else { return }
                let prefix = tk.landingPrefix
                guard !prefix.path.isEmpty else { return }
                self.landing[bookmark.id] = prefix.stored
                UserDefaults.standard.set(self.landing, forKey: "landingPrefixes")
            }
        }
    }

    // MARK: Split View

    struct SplitEntry {
        let url: String
        /// Already open tab for this entry (moved into its own window instead of opening a duplicate).
        let tab: TrackedTab?
        /// Bookmark the tab belongs to.
        let owner: String?
    }

    /// Puts each entry in its own Safari window and tiles the windows side by side in `area`
    /// (AppKit screen coordinates). A tab that is alone in its window keeps that window.
    func openSideBySide(_ entries: [SplitEntry], in area: CGRect) {
        guard status == .ok, let primary = NSScreen.screens.first else {
            if let first = entries.first { launchSafari(with: first.url) }
            return
        }
        let ph = primary.frame.maxY
        let top = Int((ph - area.maxY).rounded()), bottom = Int((ph - area.minY).rounded())
        let left = Int(area.minX.rounded()), right = Int(area.maxX.rounded())
        let n = entries.count
        var tabCounts: [Int: Int] = [:]
        for w in windows { tabCounts[w.id] = w.tabs.count }
        var reused = Set<Int>()
        let bridge = bridge
        bridge.queue.async {
            var placed: [(windowID: Int, owner: String?)] = []
            for (i, e) in entries.enumerated() {
                let l = left + (right - left) * i / n
                let r = left + (right - left) * (i + 1) / n
                var wid: Int?
                if let t = e.tab, tabCounts[t.windowID] == 1, !reused.contains(t.windowID) {
                    wid = t.windowID
                    reused.insert(t.windowID)
                } else {
                    wid = try? bridge.openWindowReturningID(url: e.tab?.url ?? e.url)
                    if let t = e.tab {
                        try? bridge.close(windowID: t.windowID, tabs: [(t.index, t.url)])
                        // Its window has one tab less, so a later entry that is its last tab reuses the window.
                        tabCounts[t.windowID, default: 1] -= 1
                    }
                }
                guard let wid else { continue }
                bridge.setBounds(windowID: wid, l: l, t: top, r: r, b: bottom)
                placed.append((wid, e.owner))
            }
            // Bring them all forward, leftmost last so it ends up in front.
            for p in placed.reversed() { bridge.bringToFront(windowID: p.windowID) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    for p in placed where !reused.contains(p.windowID) {
                        if let owner = p.owner { self.tracker.expectOwner(owner, windowID: p.windowID, index: 1) }
                    }
                    self.refresh()
                }
            }
        }
    }

    // MARK: Window placement

    /// Moves Safari windows on `screen` so they start right of `edge` (or back to the screen edge when restoring).
    func makeRoom(edge: CGFloat, previousEdge: CGFloat?, screen: NSScreen, restore: Bool) {
        guard status == .ok, let primary = NSScreen.screens.first else { return }
        let ph = primary.frame.maxY
        let vf = screen.visibleFrame, sf = screen.frame
        let sl = Int(vf.minX), sr = Int(vf.maxX), st = Int(ph - vf.maxY), sb = Int(ph - vf.minY)
        let e = Int(edge.rounded()), prev = previousEdge.map { Int($0.rounded()) }
        let fullW = Int(sf.width), fullH = Int(sf.height)
        let bridge = bridge
        bridge.queue.async {
            guard let all = try? bridge.bounds() else { return }
            for w in all {
                let cx = (w.l + w.r) / 2, cy = (w.t + w.b) / 2
                guard cx >= sl, cx <= sr, cy >= st - 40, cy <= sb else { continue }
                if w.r - w.l >= fullW && w.b - w.t >= fullH { continue } // full screen
                if restore {
                    if abs(w.l - e) <= 2 { bridge.setBounds(windowID: w.id, l: sl, t: w.t, r: w.r, b: w.b) }
                } else if w.l < e - 1 || (prev != nil && abs(w.l - prev!) <= 2 && w.l != e) {
                    let right = max(w.r, min(sr, e + 600))
                    bridge.setBounds(windowID: w.id, l: e, t: w.t, r: right, b: w.b)
                }
            }
        }
    }
}
