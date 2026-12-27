#if DEBUG
import AppKit
import SwiftUI

/// Debug-only remote control, so Hop's Safari actions can be exercised from a script:
/// post the distributed notification `dev.hop.debug` with the command as `object`.
@MainActor
enum DebugCommands {
    static var swipeHandler: ((Double) -> Void)?

    static func install(sidebarToggle: @escaping () -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("dev.hop.debug"), object: nil, queue: .main) { note in
            let cmd = note.object as? String ?? ""
            MainActor.assumeIsolated { run(cmd, sidebarToggle: sidebarToggle) }
        }
    }

    private static func run(_ cmd: String, sidebarToggle: () -> Void) {
        let safari = AppModel.shared.safari
        let parts = cmd.split(separator: " ", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        log.info("debug command: \(parts.first ?? "", privacy: .public)")
        switch parts.first {
        case "dump":
            let w = safari.windows
            let cur = safari.currentTab
            let owned = safari.ownedTabs.values.reduce(0) { $0 + $1.count }
            log.info("dump: windows=\(w.count) tabs=\(w.map(\.tabs.count), privacy: .public) current=\(cur?.index ?? -1) owned=\(owned) loose=\(safari.looseTabs.first?.tabs.count ?? 0) status=\(String(describing: safari.status), privacy: .public)")
        case "openURL":
            if let u = URL(string: arg) { safari.openURL(u) }
        case "openBookmark":
            // A synthetic bookmark exercises the Arc-style "switch to its tab or open it" path.
            safari.open(Bookmark(id: "debug-bookmark", title: "Debug", urlString: arg, children: []))
        case "activate":
            if let i = Int(arg), let t = safari.frontWindow?.tabs.first(where: { $0.index == i }) { safari.activateTab(t) }
        case "closeLast":
            if let t = safari.frontWindow?.tabs.last { safari.close([t]) }
        case "newTab":
            safari.newTab()
        case "bounds":
            let bridge = safari.bridge
            bridge.queue.async {
                let b = (try? bridge.bounds()) ?? []
                let text = b.map { "[\($0.l),\($0.t),\($0.r),\($0.b)]" }.joined(separator: " ")
                log.info("bounds: \(text, privacy: .public)")
            }
        case "setBounds":
            let v = arg.split(separator: ",").compactMap { Int($0) }
            if v.count == 4, let id = safari.frontWindow?.id {
                let bridge = safari.bridge
                bridge.queue.async { bridge.setBounds(windowID: id, l: v[0], t: v[1], r: v[2], b: v[3]) }
            }
        case "closeWindow":
            if let id = safari.frontWindow?.id {
                let bridge = safari.bridge
                bridge.queue.async { bridge.closeWindow(id: id) }
            }
        case "toggleMode":
            sidebarToggle()
        case "refresh":
            safari.refresh()
        case "swipe":
            // Feeds a synthetic two-finger trackpad swipe (began → changed… → ended) through the real recognizer.
            let dx = Double(arg) ?? -200
            swipeHandler?(dx)
        case "slide":
            let spaces = AppModel.shared.visibleSpaces
            if let i = Int(arg), spaces.indices.contains(i) { AppModel.shared.pager.slide(to: spaces[i]) }
        case "shot":
            // Renders the live sidebar (real data) to <dir>/live-sidebar.png without screen recording.
            let model = AppModel.shared
            let size = CGSize(width: model.prefs.width, height: 820)
            let hosting = NSHostingView(rootView: SidebarView(model: model)
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor)))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            window.orderFrontRegardless()
            hosting.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                hosting.displayIfNeeded()
                if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg).appendingPathComponent("live-sidebar.png"))
                }
                window.orderOut(nil)
                log.info("shot written")
            }
        case "rename":
            let m = AppModel.shared
            if arg.isEmpty { if let id = m.ui.renamingID { m.finishRename(id, title: nil) } } else { m.startRename(arg) }
        case "select":
            AppModel.shared.ui.selection = arg.split(separator: ",").map { .bookmark(String($0)) }
        case "ids":
            let lib = AppModel.shared.bookmarks.library
            for space in AppModel.shared.visibleSpaces.prefix(2) {
                log.info("ids \(space.title, privacy: .public): \(space.folder.children.prefix(8).map { "\($0.id)=\($0.isFolder ? "folder" : "link")" }, privacy: .public)")
            }
            log.info("ids favorites=\(lib.favoritesID ?? "-", privacy: .public)")
        case "pulls":
            let p = AppModel.shared.pulls
            log.info("pulls: state=\(String(describing: p.state), privacy: .public) count=\(p.byID.count) visible=\(p.isVisible) safariInFront=\(p.safariInFront) loading=\(p.isLoading) repos=\(AppModel.shared.repos.items.count)")
            if arg == "refresh" { p.refresh() }
        case "state":
            let m = AppModel.shared
            let lib = m.bookmarks.library
            log.info("state: space=\(m.currentSpace?.title ?? "-", privacy: .public) spaces=\(m.visibleSpaces.map(\.title), privacy: .public) links=\(lib.links.count) hopItems=\(lib.hopItems.count) edited=\(lib.editedItems.count) deleted=\(lib.deleted.count) selection=\(m.ui.selection.count) renaming=\(m.ui.renamingID ?? "-", privacy: .public) field=\(m.ui.renameFieldID ?? "-", privacy: .public) pagerOffset=\(m.pager.offset) top=\(m.topBookmarks.map(\.title), privacy: .public)")
        default:
            break
        }
    }
}
#endif
