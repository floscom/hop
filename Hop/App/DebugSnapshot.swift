#if DEBUG
import AppKit
import SwiftUI

/// Debug-only: `HOP_SNAPSHOT=/some/dir Hop` renders the sidebar and search UI with sample data
/// to PNG files and exits. Used to check layout without screen-recording permission.
@MainActor
enum DebugSnapshot {
    /// Captures a window on screen including its shadow.
    static func capture(_ window: NSWindow, to path: String) {
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        t.arguments = ["-x", "-l\(window.windowNumber)", path]
        try? t.run()
        t.waitUntilExit()
    }

    /// Reads the real Safari history and asks Google for suggestions, and writes only counts and timings (HOP_PROBE=history).
    /// Start it with `open -n --env …`, so Hop's own Full Disk Access counts and not the terminal's.
    private static func probeHistory(dir: String) {
        var lines: [String] = []
        func timed<T>(_ label: String, _ work: () throws -> T, _ describe: (T) -> String) {
            let start = Date()
            do {
                let value = try work()
                lines.append("\(label): \(describe(value)) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            } catch { lines.append("\(label): \(error.localizedDescription)") }
        }
        let history = SafariHistory()
        timed("read", { try SafariHistory.read(from: SafariHistory.fileURL) }) { pages in
            history.injectForSnapshot(pages)
            return "\(pages.count) pages, \(pages.filter { $0.title == $0.key }.count) untitled, newest \(Int(-(pages.first?.lastVisit.timeIntervalSinceNow ?? 0))) s ago"
        }
        for q in ["a", "goo", "git hub", "zzzzqq"] { timed("match '\(q)'", { history.matches(q, limit: 3, except: []) }) { "\($0.count) shown" } }

        let suggestions = SearchSuggestions()
        var arrived = 0
        suggestions.onChange = { arrived += 1 }
        for q in ["we", "wea", "weat", "c++ map"] {
            suggestions.update(for: q)
            RunLoop.main.run(until: Date().addingTimeInterval(q == "weat" || q == "c++ map" ? 1.5 : 0.03))
            lines.append("suggest '\(q)': answers so far \(arrived), items \(suggestions.items.prefix(3))")
        }
        try? lines.joined(separator: "\n").write(toFile: dir + "/history.txt", atomically: true, encoding: .utf8)
    }

    static func runIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["HOP_SNAPSHOT"] else { return false }
        let model = AppModel.shared

        func leaf(_ title: String, _ url: String) -> [String: Any] {
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": UUID().uuidString, "URLString": url, "URIDictionary": ["title": title]]
        }
        func folder(_ title: String, _ kids: [[String: Any]], id: String = UUID().uuidString) -> [String: Any] {
            ["WebBookmarkType": "WebBookmarkTypeList", "WebBookmarkUUID": id, "Title": title, "Children": kids]
        }
        let devID = "DEV-FOLDER"
        let root = folder("", [
            ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
            folder("BookmarksBar", [
                leaf("Mail", "https://mail.google.com/mail/u/0/#inbox"),
                leaf("Claude", "https://claude.ai/"),
                leaf("Calendar", "https://calendar.google.com/"),
                leaf("Apple", "https://www.apple.com/"),
                folder("Bookmarks", [leaf("Hacker News", "https://news.ycombinator.com/"), leaf("Swift Forums", "https://forums.swift.org/")]),
                folder("Dev", [leaf("GitHub", "https://github.com/"), leaf("Apple Developer", "https://developer.apple.com/documentation/"), leaf("Vercel", "https://vercel.com/dashboard")], id: devID),
                folder("Stats + Ads", [leaf("Analytics", "https://analytics.google.com/")]),
                leaf("Port Mapper", "http://localhost:3000/"),
                leaf("https://www.raycast.com/", "https://www.raycast.com/"),
                leaf("Swift.org", "https://www.swift.org/"),
            ]),
            folder("BookmarksMenu", [leaf("Wikipedia", "https://www.wikipedia.org/")]),
            folder("⚡️ Daily use", [leaf("Weather", "https://weather.com/")]),
            folder("com.apple.ReadingList", []),
        ])
        let data = try! PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let lib = try! BookmarkParser.parse(data: data)
        model.bookmarks.injectForSnapshot(lib)
        model.prefs.expandedFolders.insert(devID)
        model.safari.learnTitle = { title, id in model.bookmarks.learnTitle(title, for: id) }
        model.safari.injectForSnapshot([
            RawWindow(id: 1, urls: ["https://github.com/apple/swift", "https://www.raycast.com/", "https://developer.apple.com/safari/extensions/", "https://claude.ai/new"],
                      titles: ["apple/swift: The Swift Programming Language", "Raycast - Your shortcut to everything", "Safari Extensions - Safari - Apple Developer", "Claude"], current: 1),
            RawWindow(id: 2, urls: ["https://news.ycombinator.com/item?id=1"], titles: ["Show HN: Something"], current: 1),
        ], library: { model.bookmarks.library })

        model.search.history.injectForSnapshot([
            ("https://developer.apple.com/videos/", "WWDC Videos - Apple Developer", 0.1, 12),
            ("https://github.com/apple/swift", "apple/swift: The Swift Programming Language", 0.2, 9),
            ("https://dev.to/swift", "Swift - DEV Community", 1, 3),
            ("https://news.ycombinator.com/item?id=42", "Show HN: A sidebar for Safari", 2, 1),
            ("https://en.wikipedia.org/wiki/Developer", "Developer - Wikipedia", 20, 2),
        ].compactMap { HistoryPage(url: $0.0, title: $0.1, lastVisit: Date(timeIntervalSinceNow: -$0.2 * 86400), visits: $0.3) })
        model.repos.injectForSnapshot([
            Repository(fullName: "me/dev-tools", about: "Scripts for my Mac", url: "https://github.com/me/dev-tools"),
            Repository(fullName: "apple/swift", about: "The Swift Programming Language", url: "https://github.com/apple/swift"),
            Repository(fullName: "me/sidebar", about: nil, url: "https://github.com/me/sidebar"),
            Repository(fullName: "acme/dev", about: "Everything a new developer at Acme needs on their first day, from accounts to the office Wi-Fi", url: "https://github.com/acme/dev"),
        ].compactMap { $0 })
        model.search.suggestions.injectForSnapshot(["dev", "devolo", "developer", "devil wears prada", "dev tools", "devops"], for: "dev")
        model.search.suggestions.injectForSnapshot(["sidebar for safari", "sidebar css", "sidebar"], for: "sidebar")

        func render<V: View>(_ view: V, size: CGSize, name: String, dark: Bool) {
            let content = view
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let hosting = NSHostingView(rootView: content)
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderFrontRegardless()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            hosting.displayIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { print("render failed: \(name)"); return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            window.orderOut(nil)
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote \(url.path)")
        }

        func renderAll() {
            for dark in [false, true] {
                render(SidebarView(model: model), size: CGSize(width: 260, height: 820), name: "sidebar", dark: dark)
            }
            model.search.reset()
            model.search.query = "dev"
            render(SearchView(model: model.search, onHeight: { _ in }), size: CGSize(width: 660, height: 595), name: "search", dark: false)
            model.search.query = "sidebar"
            render(SearchView(model: model.search, onHeight: { _ in }), size: CGSize(width: 660, height: 420), name: "search-web", dark: true)
            model.search.query = ""
            render(SearchView(model: model.search, onHeight: { _ in }), size: CGSize(width: 660, height: 595), name: "search-empty", dark: true)
        }

        if ProcessInfo.processInfo.environment["HOP_PROBE"] == "history" {
            probeHistory(dir: dir)
            return true
        }
        if ProcessInfo.processInfo.environment["HOP_PROBE"] == "search" {
            for glass in [true, false] { SearchController(model: model).debugProbe(glass: glass, dir: dir) }
            return true
        }
        if ProcessInfo.processInfo.environment["HOP_PROBE"] == "shadow" {
            SearchController(model: model).debugShadowProbe(dir: dir)
            // The sidebar takes the keyboard while something is renamed.
            let sidebar = SidebarController(model: model)
            sidebar.show(peek: true, animated: false)
            sidebar.setFocus(true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            if let panel = NSApp.windows.first(where: { $0.isVisible && $0.contentView is TrackingContainerView }) { capture(panel, to: "\(dir)/probe-shadow-sidebar.png") }
            sidebar.setFocus(false)
            return true
        }
        if ProcessInfo.processInfo.environment["HOP_PROBE"] == "github" {
            renderPulls()
            probeGitHub()
            return true
        }
        _ = SidebarView(model: model).body // touch favicons so loading starts
        renderAll()
        // Give favicons a moment to load, then render again.
        RunLoop.main.run(until: Date().addingTimeInterval(8))
        renderAll()
        renderStates()
        DebugEditorSnapshot.run(model: model, dir: dir)
        renderPulls()
        return true

        /// The Pull Requests folder with every status, and what it says while it's empty.
        func renderPulls() {
            let expanded = model.prefs.expandedFolders
            defer { model.prefs.expandedFolders = expanded }
            model.prefs.expandedFolders = [PullRequests.folderID]
            model.connectGitHub()
            let titles = ["Keep the sidebar open while a menu is showing", "Fix login", "Add dark mode to the settings window", "Try a new layout",
                          "Update dependencies", "Faster search", "Correct typo in README", "Export bookmarks"]
            model.pulls.injectForSnapshot(PullRequest.Status.allCases.enumerated().map { i, status in
                PullRequest(id: "github:me/app#\(i + 1)", title: titles[i], url: "https://github.com/me/app/pull/\(i + 1)",
                            repo: i == 1 ? "a-repository-with-a-long-name" : "app", number: i + 1, isDraft: status == .draft, status: status)
            })
            model.safari.injectForSnapshot([RawWindow(id: 1, urls: ["https://github.com/me/app/pull/3", "https://github.com/me/app/pull/2", "https://claude.ai/new"],
                                                      titles: ["", "", "Claude"], current: 1)], library: { model.bookmarks.library })
            for dark in [false, true] { render(SidebarView(model: model), size: CGSize(width: 260, height: 820), name: "pulls", dark: dark) }
            for state in [PullRequests.State.ready, .signedOut] {
                model.pulls.injectForSnapshot([], state: state)
                render(SidebarView(model: model), size: CGSize(width: 260, height: 560), name: "pulls-empty-\(state)", dark: false)
            }
            render(SettingsView(model: model), size: CGSize(width: 480, height: 1250), name: "settings", dark: false)
        }

        /// Reads the real pull requests with gh's login; writes counts and timings, and a picture of the folder.
        func probeGitHub() {
            model.prefs.expandedFolders.insert(PullRequests.folderID)
            model.pulls.injectForSnapshot([], state: .loading)
            var lines: [String] = []
            for attempt in ["with gh", "token known"] {
                let start = Date()
                model.pulls.refresh()
                while model.pulls.isLoading, Date().timeIntervalSince(start) < 20 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                lines.append("\(attempt): \(model.pulls.state), \(model.pulls.byID.count) pull requests in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            }
            render(SidebarView(model: model), size: CGSize(width: 260, height: 560), name: "pulls-live", dark: false)

            // Off and on again drops the sample repositories and loads the real ones.
            model.repos.isEnabled = false
            let start = Date()
            model.repos.isEnabled = true
            while model.repos.isLoading, Date().timeIntervalSince(start) < 30 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            let repos = model.repos.items
            lines.append("repositories: \(repos.count) of \(Set(repos.map(\.owner)).count) owners in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            var first = 0
            let searching = Date()
            for repo in repos where model.repos.matches(repo.fullName.lowercased(), limit: 5, except: []).first?.repo == repo { first += 1 }
            lines.append("found first by full name: \(first) of \(repos.count), \(Int(Date().timeIntervalSince(searching) * 1_000_000) / max(1, repos.count)) µs per search")
            try? lines.joined(separator: "\n").write(toFile: dir + "/github.txt", atomically: true, encoding: .utf8)
        }

        /// Sidebar states that need interaction in the real app: selection, toast, a swipe in progress, the edge marker.
        func renderStates() {
            let lib = model.bookmarks.library
            let gh = lib.links.first { $0.title == "GitHub" }!.id
            let docs = lib.links.first { $0.title == "Apple Developer" }!.id
            model.ui.selection = [.bookmark(gh), .bookmark(docs)]
            model.ui.renamingID = lib.links.first { $0.title == "Vercel" }?.id
            model.ui.showToast("Deleted “Vercel”", undoName: "Delete “Vercel”")
            render(SidebarView(model: model), size: CGSize(width: 260, height: 820), name: "sidebar-selection", dark: false)
            model.ui.selection = []
            model.ui.renamingID = nil
            model.ui.hideToast()

            // On top: GitHub (from the Dev folder) joins the tiles; the drop zone and a drop marker between tiles.
            model.bookmarks.putOnTop([gh], at: 1)
            model.ui.dropTarget = ("top:end", .into)
            render(SidebarView(model: model), size: CGSize(width: 260, height: 820), name: "sidebar-ontop", dark: false)
            model.ui.dropTarget = (model.topBookmarks[2].id, .before)
            render(SidebarView(model: model), size: CGSize(width: 260, height: 820), name: "sidebar-ontop-marker", dark: true)
            model.ui.dropTarget = nil

            model.pager.width = 260
            model.pager.swipeBegan()
            model.pager.swipeChanged(-115)
            render(SidebarView(model: model), size: CGSize(width: 260, height: 820), name: "sidebar-swipe", dark: true)
            model.pager.swipeChanged(115)
            model.pager.swipeEnded()

            let edge = EdgeIndicatorWindow(screen: NSScreen.screens[0])
            edge.appear(explain: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            if let v = edge.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                let url = URL(fileURLWithPath: dir).appendingPathComponent("edge-indicator.png")
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
                print("wrote \(url.path)")
            }
            edge.disappear()
        }
    }
}
#endif
