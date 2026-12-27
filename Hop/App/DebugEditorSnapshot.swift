#if DEBUG
import AppKit

/// Debug-only: renders the bookmark editor (with the snapshot's sample data) to PNGs and
/// exercises a few edits. Called from `DebugSnapshot` when HOP_SNAPSHOT is set.
@MainActor
enum DebugEditorSnapshot {
    static func run(model: AppModel, dir: String) {
        let controller = BookmarkEditorWindowController(model: model)
        let window = controller.makeWindowIfNeeded()
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setContentSize(NSSize(width: 760, height: 560))

        func shot(_ name: String, dark: Bool) {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            guard let frameView = window.contentView?.superview else { return }
            frameView.layoutSubtreeIfNeeded()
            frameView.displayIfNeeded()
            guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote \(url.path)")
        }

        shot("editor", dark: false)
        shot("editor", dark: true)

        // Exercise edits: new folder, move, rename, delete (+ show deleted), new bookmark.
        let store = model.bookmarks
        let lib = store.library
        guard let fav = lib.favoritesID,
              let hn = lib.links.first(where: { $0.title == "Hacker News" }),
              let apple = lib.links.first(where: { $0.title == "Apple" }),
              let vercel = lib.links.first(where: { $0.title == "Vercel" }) else { print("editor ops: sample data missing"); return }
        let folder = store.createFolder(title: "Reading", in: fav)!
        store.move([hn.id], to: folder)
        store.rename(apple.id, to: "Apple Inc.")
        store.delete([vercel.id])
        let made = store.createBookmark(title: "Hop Docs", url: "example.com/hop", in: folder)!
        controller.editor?.setShowDeleted(true)
        controller.editor?.reveal(made)
        let after = store.library
        print("editor ops: folder has \(after.byID[folder]?.children.map(\.title) ?? []) apple=\(after.byID[apple.id]?.title ?? "-") deleted=\(after.deleted.map(\.title)) hop=\(after.hopItems.count) edited=\(after.editedItems.count)")
        shot("editor-ops", dark: false)

        // Undo is one step per edit.
        store.undoManager.undo()
        print("undo 1 (\(store.undoManager.redoActionName)): Hop Docs present=\(store.library.byID[made] != nil)")
        store.undoManager.undo()
        print("undo 2 (\(store.undoManager.redoActionName)): Vercel present=\(store.library.byID[vercel.id] != nil)")
        store.undoManager.redo()
        print("redo: Vercel present=\(store.library.byID[vercel.id] != nil)")

        // Inline editing: rename commits, Tab moves on to the address, Escape cancels.
        if let editor = controller.editor {
            editor.reveal(apple.id, edit: .name)
            if let fe = window.firstResponder as? NSTextView {
                fe.string = "Apple Store"
                fe.didChangeText()
                fe.insertTab(nil)                       // ends name editing with Tab → address editing starts
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let editingAddress = (window.firstResponder as? NSTextView)?.string ?? "-"
            print("inline rename: title=\(store.library.byID[apple.id]?.title ?? "-") nowEditing=\(editingAddress)")
            if let fe = window.firstResponder as? NSTextView {
                fe.string = "https://example.org/cancelled"
                fe.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            print("escape cancels: url=\(store.library.byID[apple.id]?.urlString ?? "-") firstResponder=\(type(of: window.firstResponder!))")
        }

        // Search filter.
        controller.editor?.setShowDeleted(false)
        if let field = findSearchField(window) {
            field.stringValue = "git"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        }
        shot("editor-search", dark: true)

        window.orderOut(nil)
        // Don't leave snapshot window/column/expansion state in the real app's defaults.
        let d = UserDefaults.standard
        for key in d.dictionaryRepresentation().keys where key.contains("HopBookmarkEditor") || key == "editorExpanded" {
            d.removeObject(forKey: key)
        }
    }

    private static func findSearchField(_ window: NSWindow) -> NSSearchField? {
        for item in window.toolbar?.items ?? [] {
            if let s = item as? NSSearchToolbarItem { return s.searchField }
        }
        return nil
    }
}
#endif
