import AppKit

/// A Safari window as reported over Apple Events. `current` is the 1-based index of the active tab.
struct RawWindow: Equatable, Sendable {
    let id: Int
    let urls: [String]
    let titles: [String]
    let current: Int
}

struct WindowBounds: Sendable {
    let id: Int
    let l: Int, t: Int, r: Int, b: Int
}

/// Talks to Safari via Apple Events. Every method blocks, so call them on `queue` only.
final class SafariBridge: @unchecked Sendable {
    static let bundleID = "com.apple.Safari"
    let queue = DispatchQueue(label: "hop.safari", qos: .userInitiated)

    /// Last browser windows seen (front to back). Only touched on `queue`.
    private var knownWindows: [RawWindow] = []

    var runningApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first { !$0.isTerminated }
    }

    var isRunning: Bool { runningApp != nil }

    static var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    private func client() throws -> AEClient {
        guard let pid = runningApp?.processIdentifier else { throw AEError(code: AEError.notRunning) }
        return AEClient(pid: pid)
    }

    // MARK: Permission

    func permission(ask: Bool) -> OSStatus {
        guard let c = try? client() else { return OSStatus(AEError.notRunning) }
        return c.permission(ask: ask)
    }

    // MARK: Reading

    func snapshot() throws -> [RawWindow] {
        let c = try client()
        let wins = AE.every(AE.window)
        let ids = try c.get(AE.property(AE.id, of: wins))?.items.compactMap(\.int) ?? []
        guard !ids.isEmpty else { knownWindows = []; return [] }

        var result: [RawWindow] = []
        do {
            // Fast path: three events for every tab of every window.
            let tabs = AE.every(AE.tab, of: wins)
            let urls = try c.get(AE.property(AE.url, of: tabs))?.items ?? []
            let names = try c.get(AE.property(AE.name, of: tabs))?.items ?? []
            let current = try c.get(AE.property(AE.index, of: AE.property(AE.currentTab, of: wins)))?.items ?? []
            if urls.count == ids.count, names.count == ids.count, current.count == ids.count {
                for i in ids.indices {
                    let u = urls[i].items.map(\.string)
                    let n = names[i].items.map(\.string)
                    guard !u.isEmpty, u.count == n.count else { continue }
                    result.append(RawWindow(id: ids[i], urls: u, titles: n, current: current[i].int ?? 1))
                }
                knownWindows = result
                return result
            }
        } catch let e as AEError where e.code == AEError.notPermitted || e.code == AEError.wouldRequireConsent {
            throw e
        } catch {
            // Some window without tabs (e.g. Settings) broke the batch – fall back to per-window reads.
        }

        for id in ids {
            let w = AE.element(AE.window, id: id)
            guard let u = try? c.get(AE.property(AE.url, of: AE.every(AE.tab, of: w)))?.items.map(\.string), !u.isEmpty else { continue }
            let n = (try? c.get(AE.property(AE.name, of: AE.every(AE.tab, of: w)))?.items.map(\.string)) ?? []
            let cur = (try? c.get(AE.property(AE.index, of: AE.property(AE.currentTab, of: w))))?.int ?? 1
            result.append(RawWindow(id: id, urls: u, titles: n.count == u.count ? n : u, current: cur))
        }
        knownWindows = result
        return result
    }

    func bounds() throws -> [WindowBounds] {
        let c = try client()
        return knownWindows.compactMap { w in
            guard let r = (try? c.get(AE.property(AE.bounds, of: AE.element(AE.window, id: w.id))))?.rect else { return nil }
            return WindowBounds(id: w.id, l: r.l, t: r.t, r: r.r, b: r.b)
        }
    }

    // MARK: Commands

    func activateApp() {
        guard let c = try? client() else { return }
        _ = try? c.send("misc", "actv")
    }

    /// Selects a tab and brings its window to the front.
    func activate(windowID: Int, index: Int, expectedURL: String) throws {
        let c = try client()
        let w = AE.element(AE.window, id: windowID)
        var target = index
        // The tab may have moved since the last snapshot – find it again by URL.
        if let urls = try? c.get(AE.property(AE.url, of: AE.every(AE.tab, of: w)))?.items.map(\.string),
           urls.indices.contains(index - 1) == false || urls[index - 1] != expectedURL,
           let found = urls.firstIndex(of: expectedURL) {
            target = found + 1
        }
        try c.set(AE.property(AE.currentTab, of: w), to: AE.element(AE.tab, index: target, of: w))
        try? c.set(AE.property(AE.miniaturized, of: w), to: NSAppleEventDescriptor(boolean: false))
        try? c.set(AE.property(AE.index, of: w), to: NSAppleEventDescriptor(int32: 1))
        _ = try? c.send("misc", "actv")
    }

    /// Opens a new tab (optionally with a URL) at the end of a window and selects it.
    /// Returns the window id and tab index of the new tab.
    @discardableResult
    func openTab(url: String?, windowID: Int?) throws -> (windowID: Int, index: Int)? {
        let c = try client()
        let known = knownWindows.map(\.id)
        guard let wid = windowID.flatMap({ known.contains($0) ? $0 : nil }) ?? known.first else {
            try openWindow(url: url)
            return nil
        }
        let w = AE.element(AE.window, id: wid)
        var params: [(FourCharCode, NSAppleEventDescriptor)] = [
            (AE.code("kocl"), NSAppleEventDescriptor(typeCode: AE.tab)),
            (AE.code("insh"), AE.endOf(AE.every(AE.tab, of: w))),
        ]
        if let url { params.append((AE.code("prdt"), AE.properties([(AE.url, NSAppleEventDescriptor(string: url))]))) }
        try c.send("core", "crel", params: params)
        try c.set(AE.property(AE.currentTab, of: w), to: AE.lastElement(AE.tab, of: w))
        let index = (try? c.get(AE.property(AE.index, of: AE.property(AE.currentTab, of: w))))?.int
        try? c.set(AE.property(AE.miniaturized, of: w), to: NSAppleEventDescriptor(boolean: false))
        try? c.set(AE.property(AE.index, of: w), to: NSAppleEventDescriptor(int32: 1))
        _ = try? c.send("misc", "actv")
        return index.map { (wid, $0) }
    }

    func openWindow(url: String?) throws {
        let c = try client()
        var params: [(FourCharCode, NSAppleEventDescriptor)] = [(AE.code("kocl"), NSAppleEventDescriptor(typeCode: AE.document))]
        if let url { params.append((AE.code("prdt"), AE.properties([(AE.url, NSAppleEventDescriptor(string: url))]))) }
        try c.send("core", "crel", params: params)
        _ = try? c.send("misc", "actv")
    }

    /// Opens a new window with `url` and returns its id (the new window is the front one).
    func openWindowReturningID(url: String) throws -> Int? {
        try openWindow(url: url)
        let c = try client()
        return try c.get(AE.property(AE.id, of: AE.element(AE.window, index: 1)))?.int
    }

    func bringToFront(windowID: Int) {
        guard let c = try? client() else { return }
        let w = AE.element(AE.window, id: windowID)
        try? c.set(AE.property(AE.miniaturized, of: w), to: NSAppleEventDescriptor(boolean: false))
        try? c.set(AE.property(AE.index, of: w), to: NSAppleEventDescriptor(int32: 1))
        _ = try? c.send("misc", "actv")
    }

    func navigate(windowID: Int, index: Int, url: String) throws {
        let c = try client()
        let w = AE.element(AE.window, id: windowID)
        try c.set(AE.property(AE.url, of: AE.element(AE.tab, index: index, of: w)), to: NSAppleEventDescriptor(string: url))
        _ = try? c.send("misc", "actv")
    }

    /// Closes tabs, verifying each one still shows the URL we expect so we never close the wrong tab.
    /// If this would close every tab of the window, an empty tab is opened first so the window survives.
    func close(windowID: Int, tabs: [(index: Int, url: String)]) throws {
        let c = try client()
        let w = AE.element(AE.window, id: windowID)
        guard let urls = try c.get(AE.property(AE.url, of: AE.every(AE.tab, of: w)))?.items.map(\.string) else { return }

        var indexes: [Int] = []
        var claimed = Set<Int>()
        for t in tabs {
            if urls.indices.contains(t.index - 1), urls[t.index - 1] == t.url, !claimed.contains(t.index) {
                indexes.append(t.index); claimed.insert(t.index)
            } else if let i = urls.indices.first(where: { urls[$0] == t.url && !claimed.contains($0 + 1) }) {
                indexes.append(i + 1); claimed.insert(i + 1)
            }
        }
        guard !indexes.isEmpty else { return }
        if indexes.count >= urls.count {
            try c.send("core", "crel", params: [
                (AE.code("kocl"), NSAppleEventDescriptor(typeCode: AE.tab)),
                (AE.code("insh"), AE.endOf(AE.every(AE.tab, of: w))),
            ])
            try? c.set(AE.property(AE.currentTab, of: w), to: AE.lastElement(AE.tab, of: w))
        }
        for i in indexes.sorted(by: >) {
            _ = try? c.send("core", "clos", direct: AE.element(AE.tab, index: i, of: w))
        }
    }

    func closeWindow(id: Int) {
        guard let c = try? client() else { return }
        _ = try? c.send("core", "clos", direct: AE.element(AE.window, id: id))
    }

    func setBounds(windowID: Int, l: Int, t: Int, r: Int, b: Int) {
        guard let c = try? client() else { return }
        try? c.set(AE.property(AE.bounds, of: AE.element(AE.window, id: windowID)), to: AE.list([l, t, r, b]))
    }
}
