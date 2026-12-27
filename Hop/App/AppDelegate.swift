import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = AppModel.shared
    private var sidebar: SidebarController!
    private var search: SearchController!
    private lazy var settings = SettingsWindowController(model: model)
    private lazy var editor = BookmarkEditorWindowController(model: model)
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(Updater.checkForUpdates(_:)), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()

        model.start()
        sidebar = SidebarController(model: model)
        search = SearchController(model: model)
        model.actions = .init(
            toggleSidebarMode: { [weak self] in self?.sidebar.toggleMode() },
            showSearch: { [weak self] tab in self?.search.show(editing: tab) },
            showSettings: { [weak self] in self?.settings.show() },
            showEditor: { [weak self] id, editAddress in self?.editor.show(select: id, editAddress: editAddress) },
            renameInEditor: { [weak self] id in self?.editor.show(select: id, rename: true) },
            focusSidebar: { [weak self] on in self?.sidebar.setFocus(on) },
            sideBySideArea: { [weak self] in self?.sidebar.sideBySideArea }
        )
        model.safari.onNewWindows = { [weak self] _ in self?.sidebar.safariWindowsAppeared() }

        setUpStatusItem()
        Updater.shared.onPendingChange = { [weak self] pending in
            self?.updateItem.title = pending ? "Update Available…" : "Check for Updates…"
        }
        Updater.shared.start()

        HotKeys.shared.define(.commandT) { [weak self] in self?.search.toggle() }
        HotKeys.shared.define(.optionCommandS) { [weak self] in self?.sidebar.toggleMode() }

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontmostChanged() }
        }
        frontmostChanged()
        sidebar.start()
        #if DEBUG
        DebugCommands.install { [weak self] in self?.sidebar.toggleMode() }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.sync.flush()
        model.bookmarks.flush()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model.prefs.mode == .autoHide { model.prefs.mode = .pinned }
        return false
    }

    private func frontmostChanged() {
        let front = NSWorkspace.shared.frontmostApplication
        let isSafari = front?.bundleIdentifier == SafariBridge.bundleID
        let isHop = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        // ⌘T / ⌥⌘S belong to Hop only while Safari (or Hop itself) is in front.
        HotKeys.shared.setEnabled(isSafari || isHop)
        model.safari.frontmostChanged(isSafari: isSafari)
        model.pulls.safariInFront = isSafari
        sidebar.frontmostChanged(isSafari: isSafari, isHop: isHop)
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Hop")
        let menu = NSMenu()
        menu.delegate = self
        toggleItem = menu.addItem(withTitle: "Hide Sidebar", action: #selector(toggleSidebar), keyEquivalent: "")
        menu.addItem(withTitle: "Search Bookmarks & Tabs…", action: #selector(openSearch), keyEquivalent: "")
        menu.addItem(withTitle: "Edit Bookmarks…", action: #selector(openEditor), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Reload Bookmarks", action: #selector(reloadBookmarks), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Hop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        updateItem.target = Updater.shared
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        toggleItem.title = model.prefs.mode == .pinned ? "Hide Sidebar" : "Keep Sidebar Open"
    }

    @objc private func toggleSidebar() { sidebar.toggleMode() }
    @objc private func openSearch() { search.show(editing: nil) }
    @objc private func openEditor() { editor.show() }
    @objc private func reloadBookmarks() { model.bookmarks.reload(force: true) }
    @objc private func openSettings() { settings.show() }

    /// Hidden main menu so ⌘C/⌘V/⌘A work in the search field. Deliberately no ⌘Q here:
    /// the search panel takes keys while Safari is in front, and ⌘Q must not quit Hop by accident.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu(title: "Hop")
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        return main
    }
}
